import Darwin
import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// The duplicates section's flow on `ScanModel` (#80): a search over a scanned throwaway folder of
/// identical files, the ticks it shows, and what a move to the Trash leaves of them. The files are
/// real, read by the real search; the Trash is a folder of the test's. Serialized: each test runs a
/// whole scan on the main actor, and waits on the model's own work.
@Suite(.serialized) @MainActor
struct DuplicatesFlowTests {
    // MARK: The search

    @Test func searchFindsTheGroupWithItsOriginalUntickedAndTheOtherCopiesTicked() async throws {
        let folder = try ThrowawayFolder()
        try write("a/film.bin", in: folder, created: 0)
        try write("b/film copy.bin", in: folder, created: 1)
        try write("c/deep/film copy 2.bin", in: folder, created: 2)
        // As long as the copies, other data: no copy of anything.
        try write("unique.bin", in: folder, byte: 0x3C, created: 0)
        let fixture = try await scan(folder)
        let model = fixture.model
        #expect(model.duplicates == .idle)

        let search = try await findDuplicates(model)

        #expect(!search.wasCancelled)
        #expect(search.unreadable == 0)
        try #require(search.groups.count == 1)
        let group = search.groups[0]
        // The oldest copy is the original, first; the unique file is in no group.
        #expect(fixture.names(group.copies) == ["a/film.bin", "b/film copy.bin", "c/deep/film copy 2.bin"])
        #expect(group.copies.map { group.role(of: $0) } == [.original, .copy, .copy])
        #expect(search.recoverable == 2 * UInt64(Self.length))
        // The ticks are the preselection, the user chose nothing: every copy but the original.
        #expect(model.duplicateTicks == DuplicateTicks())
        #expect(group.copies.map { model.isTicked($0, in: group) } == [false, true, true])
        #expect(fixture.names(model.tickedDuplicates(search)) == ["b/film copy.bin", "c/deep/film copy 2.bin"])
        #expect(model.bulkTickState(of: search) == .some)

        // The original is the copy that stays: its tick is refused, and the model says why.
        #expect(model.tickBlock(group.original, in: group) == .lastOwnCopy)
        model.setTicked(group.original, in: group, true)
        #expect(group.copies.map { model.isTicked($0, in: group) } == [false, true, true])
        // Once another copy is unticked the original may go instead, and that copy then stays.
        model.setTicked(group.copies[1], in: group, false)
        #expect(model.tickBlock(group.original, in: group) == nil)
        model.setTicked(group.original, in: group, true)
        #expect(group.copies.map { model.isTicked($0, in: group) } == [true, false, true])
        #expect(model.tickBlock(group.copies[1], in: group) == .lastOwnCopy)
        withExtendedLifetime(folder) {}
    }

    // MARK: Moving copies to the Trash

    @Test func trashingTheTickedCopiesMovesOnlyThemAndTheGroupNoLongerNamesThem() async throws {
        let folder = try ThrowawayFolder()
        try write("a/film.bin", in: folder, created: 0)
        try write("b/film copy.bin", in: folder, created: 1)
        try write("c/film copy 2.bin", in: folder, created: 2)
        try write("d/film copy 3.bin", in: folder, created: 3)
        try write("unique.bin", in: folder, byte: 0x3C, created: 0)
        let fixture = try await scan(folder)
        let model = fixture.model
        let search = try await findDuplicates(model)
        try #require(search.groups.count == 1)
        let group = search.groups[0]
        try #require(fixture.names(group.copies) == ["a/film.bin", "b/film copy.bin", "c/film copy 2.bin", "d/film copy 3.bin"])
        // The user keeps c too.
        model.setTicked(group.copies[2], in: group, false)
        let ticked = [group.copies[1].node, group.copies[3].node]
        try #require(model.tickedDuplicates(search).map(\.node) == ticked)

        // The section's "Sposta nel Cestino…": the sheet opens on the ticked copies, with their group.
        model.requestDuplicateTrash()
        try await waitUntil { model.pendingTrash != nil }
        #expect(Set(model.pendingTrash ?? []) == Set(ticked))
        #expect(model.pendingDuplicateGroups == [group])
        let outcome = try await confirmTrash(model)

        // Only the ticked copies moved, through the fake Trash.
        #expect(Set(outcome.moved.map(\.node)) == Set(ticked))
        #expect(outcome.skipped.isEmpty)
        #expect(Set(fixture.trash.moved) == [fixture.path("b/film copy.bin"), fixture.path("d/film copy 3.bin")])
        #expect(fixture.onDisk() == ["a/film.bin", "c/film copy 2.bin", "unique.bin"])
        // The same group, without them: nothing ticked, and no copy of it is one that moved.
        let after = try found(model)
        try #require(after.groups.count == 1)
        let left = after.groups[0]
        #expect(left.id == group.id)
        #expect(fixture.names(left.copies) == ["a/film.bin", "c/film copy 2.bin"])
        #expect(left.copies.map { model.isTicked($0, in: left) } == [false, false])
        #expect(model.tickedDuplicates(after).isEmpty)
        #expect(model.bulkTickState(of: after) == .none)
        // The request closed, its groups with it.
        #expect(model.pendingDuplicateGroups == nil)
        withExtendedLifetime(folder) {}
    }

    @Test func everyCopyAskedForStillLeavesOneOnDisk() async throws {
        let folder = try ThrowawayFolder()
        try write("a/film.bin", in: folder, created: 0)
        try write("b/film copy.bin", in: folder, created: 1)
        try write("c/film copy 2.bin", in: folder, created: 2)
        let fixture = try await scan(folder)
        let model = fixture.model
        let search = try await findDuplicates(model)
        try #require(search.groups.count == 1)
        let group = search.groups[0]
        let all = group.copies.map(\.node)

        // More than the ticks allow: the group goes with the request, so the store keeps one copy.
        model.requestTrash(all, keeping: [group])
        try await waitUntil { model.pendingTrash != nil }
        let ids = try #require(model.pendingTrash)
        #expect(Set(ids) == Set(all))
        // What the sheet greys out before the move: one copy, the last.
        let preview = try #require(await model.trashPreview(ids, keeping: model.pendingDuplicateGroups))
        #expect(preview.values.map { $0 } == [.lastCopy])
        let outcome = try await confirmTrash(model)

        #expect(outcome.moved.count == 2)
        #expect(outcome.skipped.map(\.reason) == [.lastCopy])
        #expect(fixture.trash.moved.count == 2)
        // The copy that stayed is the one the store skipped.
        let kept = try #require(group.copies.first { $0.node == outcome.skipped.first?.node })
        #expect(fixture.onDisk() == fixture.names([kept]))
        // One copy is no group.
        #expect(try found(model).groups.isEmpty)
        withExtendedLifetime(folder) {}
    }

    @Test func trashingAFolderDropsTheCopiesInsideItFromTheirGroups() async throws {
        let folder = try ThrowawayFolder()
        try write("keep/film.bin", in: folder, created: 0)
        try write("folder/film copy.bin", in: folder, created: 1)
        try write("folder/sub/film copy 2.bin", in: folder, created: 2)
        try write("other/film copy 3.bin", in: folder, created: 3)
        // A second group, with all its copies but one inside the folder, its original too.
        try write("folder/song.bin", in: folder, byte: 0x3C, created: 0)
        try write("folder/sub/song copy.bin", in: folder, byte: 0x3C, created: 1)
        try write("music/song copy 2.bin", in: folder, byte: 0x3C, created: 2)
        let fixture = try await scan(folder)
        let model = fixture.model
        let search = try await findDuplicates(model)
        try #require(search.groups.map { fixture.names($0.copies) } == [
            ["keep/film.bin", "folder/film copy.bin", "folder/sub/film copy 2.bin", "other/film copy 3.bin"],
            ["folder/song.bin", "folder/sub/song copy.bin", "music/song copy 2.bin"],
        ])
        let film = search.groups[0]

        // The folder goes as any item of the tree does: no copy is asked for, no group goes with it.
        let id = try #require(await fixture.store.node(atPath: fixture.path("folder")))
        model.requestTrash([id])
        try await waitUntil { model.pendingTrash != nil }
        #expect(model.pendingDuplicateGroups == nil)
        let outcome = try await confirmTrash(model)

        #expect(outcome.moved.map(\.node) == [id])
        #expect(fixture.trash.moved == [fixture.path("folder")])
        #expect(fixture.onDisk() == ["keep/film.bin", "music/song copy 2.bin", "other/film copy 3.bin"])
        // The copies that went with it left their groups: the films' keeps its two others, ticked as
        // they were, and the songs', left with one copy, is gone.
        let after = try found(model)
        try #require(after.groups.count == 1)
        let left = after.groups[0]
        #expect(left.id == film.id)
        #expect(fixture.names(left.copies) == ["keep/film.bin", "other/film copy 3.bin"])
        #expect(left.copies.map { model.isTicked($0, in: left) } == [false, true])
        #expect(fixture.names(model.tickedDuplicates(after)) == ["other/film copy 3.bin"])
        withExtendedLifetime(folder) {}
    }

    @Test func ticksTheUserDidNotTouchStayWhenATrashPicksTheOriginalAgain() async throws {
        let folder = try ThrowawayFolder()
        // The original, a clone of it (same data blocks: trashing it frees nothing, so it starts
        // unticked) and a copy of its own.
        try write("a/film.bin", in: folder, created: 0)
        try clone("a/film.bin", to: "b/film clone.bin", in: folder, created: 2)
        try write("c/film copy.bin", in: folder, created: 1)
        // A group the trash does not touch, with a tick of the user's.
        try write("x/song.bin", in: folder, byte: 0x3C, created: 0)
        try write("y/song copy.bin", in: folder, byte: 0x3C, created: 1)
        try write("z/song copy 2.bin", in: folder, byte: 0x3C, created: 2)
        let fixture = try await scan(folder)
        let model = fixture.model
        let search = try await findDuplicates(model)
        try #require(search.groups.map { fixture.names($0.copies) } == [
            ["x/song.bin", "y/song copy.bin", "z/song copy 2.bin"],
            ["a/film.bin", "b/film clone.bin", "c/film copy.bin"],
        ])
        let songs = search.groups[0], films = search.groups[1]
        try #require(films.copies.map { model.isTicked($0, in: films) } == [false, false, true])
        model.setTicked(songs.copies[1], in: songs, false)
        try #require(songs.copies.map { model.isTicked($0, in: songs) } == [false, false, true])

        // The original's own "Sposta nel Cestino…": allowed, another copy of the user's stays.
        let original = films.original
        #expect(films.mayTrashAlone(original))
        model.requestTrash([original.node], keeping: [films])
        try await waitUntil { model.pendingTrash != nil }
        let outcome = try await confirmTrash(model)
        #expect(outcome.moved.map(\.node) == [original.node])
        #expect(fixture.trash.moved == [fixture.path("a/film.bin")])

        let after = try found(model)
        try #require(after.groups.count == 2)
        // The group is still the one it was (its `id` is what keeps its row open).
        let left = try #require(after.groups.first { $0.id == films.id })
        // The older of the two left is the original now. Against it the preselection would flip
        // both ticks; they stay as the user saw them.
        #expect(fixture.names(left.copies) == ["c/film copy.bin", "b/film clone.bin"])
        #expect(left.copies.map(left.preselected) == [false, true])
        #expect(left.copies.map { model.isTicked($0, in: left) } == [true, false])
        // The other group is as it was, the user's tick too.
        let others = try #require(after.groups.first { $0.id == songs.id })
        #expect(others == songs)
        #expect(others.copies.map { model.isTicked($0, in: others) } == [false, false, true])
        withExtendedLifetime(folder) {}
    }

    @Test func trashingTheOnlyUntickedCopyLeavesTheNewOriginalUnticked() async throws {
        let folder = try ThrowawayFolder()
        try write("a/film.bin", in: folder, created: 0)
        try write("b/film copy.bin", in: folder, created: 1)
        try write("c/film copy 2.bin", in: folder, created: 2)
        let fixture = try await scan(folder)
        let model = fixture.model
        let search = try await findDuplicates(model)
        try #require(search.groups.count == 1)
        let group = search.groups[0]
        // Ticks of the user's own on b and c: unticked, then ticked again.
        for copy in group.copies.dropFirst() {
            model.setTicked(copy, in: group, false)
            model.setTicked(copy, in: group, true)
        }
        try #require(group.copies.map { model.isTicked($0, in: group) } == [false, true, true])

        // The original goes as an item of the tree: no group goes with the request.
        model.requestTrash([group.original.node])
        try await waitUntil { model.pendingTrash != nil }
        #expect(model.pendingDuplicateGroups == nil)
        let outcome = try await confirmTrash(model)
        #expect(fixture.trash.moved == [fixture.path("a/film.bin")])
        try #require(outcome.moved.count == 1)

        // Two ticked copies are left, and the Trash would keep one: the ticks say which.
        let after = try found(model)
        try #require(after.groups.count == 1)
        let left = after.groups[0]
        #expect(left.id == group.id)
        #expect(fixture.names(left.copies) == ["b/film copy.bin", "c/film copy 2.bin"])
        #expect(left.copies.map { model.isTicked($0, in: left) } == [false, true])
        #expect(model.tickBlock(left.original, in: left) == .lastOwnCopy)
        #expect(fixture.names(model.tickedDuplicates(after)) == ["c/film copy 2.bin"])
        withExtendedLifetime(folder) {}
    }

    // MARK: The footer checkbox

    @Test func footerClickIsOfferedOnlyWhileItWouldChangeATick() async throws {
        let folder = try ThrowawayFolder()
        try write("a/film.bin", in: folder, created: 0)
        try write("b/film copy.bin", in: folder, created: 1)
        try write("c/film copy 2.bin", in: folder, created: 2)
        let fixture = try await scan(folder)
        let model = fixture.model
        let search = try await findDuplicates(model)
        try #require(search.groups.count == 1)
        let group = search.groups[0]
        func ticks() -> [Bool] { group.copies.map { model.isTicked($0, in: group) } }
        try #require(ticks() == [false, true, true])

        // Some ticked: a click unticks them all.
        #expect(model.bulkTickAction(of: search) == .untickAll)
        #expect(model.canApplyBulkTick(to: search))
        model.applyBulkTick(to: search)
        #expect(ticks() == [false, false, false])
        #expect(model.bulkTickState(of: search) == .none)
        // None ticked: a click brings the preselection back, never the original with it.
        #expect(model.bulkTickAction(of: search) == .restorePreselection)
        #expect(model.canApplyBulkTick(to: search))
        model.applyBulkTick(to: search)
        #expect(ticks() == [false, true, true])
        #expect(model.bulkTickState(of: search) == .some)

        // Once the ticked copies are in the Trash no group is left: a click would change nothing,
        // and the model says so (the checkbox is disabled); applied all the same, it changes nothing.
        model.requestDuplicateTrash()
        try await waitUntil { model.pendingTrash != nil }
        let outcome = try await confirmTrash(model)
        try #require(outcome.moved.count == 2)
        let after = try found(model)
        #expect(after.groups.isEmpty)
        #expect(!model.canApplyBulkTick(to: after))
        let before = model.duplicateTicks
        model.applyBulkTick(to: after)
        #expect(model.duplicateTicks == before)
        #expect(model.tickedDuplicates(after).isEmpty)
        withExtendedLifetime(folder) {}
    }

    @Test func footerTickAllLeavesEachGroupsOriginalUnticked() async throws {
        let folder = try ThrowawayFolder()
        // Copies inside a project (a folder holding `.git`) are never preselected: with nothing to
        // bring back, the footer's click is "tick all".
        try FileManager.default.createDirectory(at: folder.scanRoot.appending(path: "project/.git"),
                                                withIntermediateDirectories: true)
        try write("project/film.bin", in: folder, created: 0)
        try write("project/lib/film copy.bin", in: folder, created: 1)
        try write("project/lib/film other copy.bin", in: folder, created: 2)
        try write("project/song.bin", in: folder, byte: 0x3C, created: 0)
        try write("project/lib/song copy.bin", in: folder, byte: 0x3C, created: 1)
        let fixture = try await scan(folder)
        let model = fixture.model
        let search = try await findDuplicates(model)
        try #require(search.groups.map { fixture.names($0.copies) } == [
            ["project/film.bin", "project/lib/film copy.bin", "project/lib/film other copy.bin"],
            ["project/song.bin", "project/lib/song copy.bin"],
        ])
        func ticks() -> [[Bool]] { search.groups.map { group in group.copies.map { model.isTicked($0, in: group) } } }
        try #require(ticks() == [[false, false, false], [false, false]])

        #expect(model.bulkTickAction(of: search) == .tickAll)
        #expect(model.canApplyBulkTick(to: search))
        model.applyBulkTick(to: search)
        // Every copy but each group's original: the state is never "all".
        #expect(ticks() == [[false, true, true], [false, true]])
        #expect(model.bulkTickState(of: search) == .some)
        #expect(search.groups.allSatisfy { model.tickBlock($0.original, in: $0) == .lastOwnCopy })
        // The next click unticks them.
        #expect(model.bulkTickAction(of: search) == .untickAll)
        #expect(model.canApplyBulkTick(to: search))
        model.applyBulkTick(to: search)
        #expect(ticks() == [[false, false, false], [false, false]])
        withExtendedLifetime(folder) {}
    }

    // MARK: Copies others can write (#62)

    @Test func aCopyOthersCanWriteIsForeignAndNeverTheCopyThatStays() async throws {
        let folder = try ThrowawayFolder()
        try write("a/film.bin", in: folder, created: 1)
        try write("b/film copy.bin", in: folder, created: 2)
        // The oldest, but writable by its group: another user could change it or take it away.
        try write("shared/film copy 2.bin", in: folder, created: 0)
        try openToOthers("shared/film copy 2.bin", in: folder)
        let fixture = try await scan(folder)
        let model = fixture.model
        let search = try await findDuplicates(model)
        try #require(search.groups.count == 1)
        let group = search.groups[0]
        // It is last and labelled as such, not the original, though it is the oldest.
        #expect(fixture.names(group.copies) == ["a/film.bin", "b/film copy.bin", "shared/film copy 2.bin"])
        #expect(group.copies.map { group.role(of: $0) } == [.original, .copy, .foreign])
        #expect(group.copies.map { model.isTicked($0, in: group) } == [false, true, true])

        // Left unticked, it does not free the original's tick: one of the user's own must stay.
        model.setTicked(group.copies[2], in: group, false)
        #expect(model.tickBlock(group.original, in: group) == .lastOwnCopy)
        model.setTicked(group.original, in: group, true)
        #expect(group.copies.map { model.isTicked($0, in: group) } == [false, true, false])

        // The ticked copy goes; the user's last own copy is then left beside the foreign one.
        model.requestDuplicateTrash()
        try await waitUntil { model.pendingTrash != nil }
        let outcome = try await confirmTrash(model)
        #expect(outcome.skipped.isEmpty)
        #expect(fixture.trash.moved == [fixture.path("b/film copy.bin")])
        let after = try found(model)
        try #require(after.groups.count == 1)
        let left = after.groups[0]
        #expect(fixture.names(left.copies) == ["a/film.bin", "shared/film copy 2.bin"])
        #expect(left.copies.map { left.role(of: $0) } == [.original, .foreign])
        #expect(left.copies.map { model.isTicked($0, in: left) } == [false, false])
        // Its tick stays refused, and so does its own "Sposta nel Cestino…" (`mayTrashAlone`).
        #expect(model.tickBlock(left.original, in: left) == .lastOwnCopy)
        #expect(!left.mayTrashAlone(left.original))
        #expect(left.mayTrashAlone(left.copies[1]))
        withExtendedLifetime(folder) {}
    }

    @Test func aSearchOfForeignCopiesOnlyOffersNoTickAndNoFooterClick() async throws {
        let folder = try ThrowawayFolder()
        try write("shared/film.bin", in: folder, created: 0)
        try write("shared/film copy.bin", in: folder, created: 1)
        try openToOthers("shared/film.bin", in: folder)
        try openToOthers("shared/film copy.bin", in: folder)
        let fixture = try await scan(folder)
        let model = fixture.model
        let search = try await findDuplicates(model)
        try #require(search.groups.count == 1)
        let group = search.groups[0]
        func ticks() -> [Bool] { group.copies.map { model.isTicked($0, in: group) } }

        // The Trash keeps them all: none is "(originale)", none is ticked, nothing would be freed.
        #expect(group.copies.map { group.role(of: $0) } == [.foreign, .foreign])
        #expect(ticks() == [false, false])
        #expect(search.recoverable == 0)
        #expect(group.copies.map { model.tickBlock($0, in: group) } == [.allForeign, .allForeign])
        model.setTicked(group.copies[1], in: group, true)
        #expect(ticks() == [false, false])
        // The footer's click would tick nothing: the model says so, and applied all the same it
        // ticks nothing.
        #expect(model.bulkTickState(of: search) == .none)
        #expect(!model.canApplyBulkTick(to: search))
        model.applyBulkTick(to: search)
        #expect(ticks() == [false, false])
        #expect(model.tickedDuplicates(search).isEmpty)
        withExtendedLifetime(folder) {}
    }

    // MARK: Fixtures

    /// Each fixture file's length: above `SafetyRules.duplicateMinSize`, below which the search
    /// leaves a file out.
    private static let length = 1 << 20

    /// A scanned throwaway folder and its model, whose Trash is `trash`.
    private struct Fixture {
        let model: ScanModel
        let store: ScanStore
        let trash: FakeTrash
        /// The scanned folder's path, as the tree names it.
        let root: String

        /// The path in the tree of `name`, a path below the scanned folder.
        func path(_ name: String) -> String { root + "/" + name }

        /// The copies' paths below the scanned folder, in their order.
        func names(_ copies: [DuplicateCopy]) -> [String] {
            copies.map { $0.path.hasPrefix(root + "/") ? String($0.path.dropFirst(root.count + 1)) : $0.path }
        }

        /// The fixture's files still in the scanned folder, sorted.
        func onDisk() -> [String] {
            let files = FileManager.default.enumerator(atPath: root)?.compactMap { $0 as? String } ?? []
            return files.filter { $0.hasSuffix(".bin") }.sorted()
        }
    }

    /// Writes a file of `length` bytes, all `byte`, at `name` below the scanned folder: files of one
    /// `byte` are copies of each other. `created` orders the creation dates (hours after a fixed
    /// day): the oldest copy of a group is its original (`DuplicateGroup`), so the fixture says
    /// which one that is.
    private func write(_ name: String, in folder: ThrowawayFolder, byte: UInt8 = 0xA5, created: Int) throws {
        let url = folder.scanRoot.appending(path: name, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: byte, count: Self.length).write(to: url, options: .withoutOverwriting)
        try setCreation(created, of: url)
    }

    /// Makes `name` an APFS clone of `source` (the same data blocks), created at `created`.
    private func clone(_ source: String, to name: String, in folder: ThrowawayFolder, created: Int) throws {
        let from = folder.scanRoot.appending(path: source, directoryHint: .notDirectory)
        let url = folder.scanRoot.appending(path: name, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard clonefile(from.path(percentEncoded: false), url.path(percentEncoded: false), 0) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try setCreation(created, of: url)
    }

    /// Makes the file at `name` writable by its group: a copy another user could change or remove,
    /// which is what the search calls foreign (`SystemFileContentReader.isForeign`). The file stays
    /// the test's own, in its throwaway folder.
    private func openToOthers(_ name: String, in folder: ThrowawayFolder) throws {
        let url = folder.scanRoot.appending(path: name, directoryHint: .notDirectory)
        try FileManager.default.setAttributes([.posixPermissions: 0o664], ofItemAtPath: url.path(percentEncoded: false))
    }

    private func setCreation(_ hours: Int, of url: URL) throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000 + TimeInterval(hours) * 3600)
        try FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: url.path(percentEncoded: false))
    }

    /// Scans `folder` to the end on a model whose Trash is the folder's own, and waits until the
    /// Trash is available.
    private func scan(_ folder: ThrowawayFolder) async throws -> Fixture {
        let target = ScanTarget.folder(folder.scanRoot)
        let trash = FakeTrash(trash: folder.trash)
        let (model, _) = try makeModel(trash: trash)
        model.start(target)
        try await settle(model)
        try await waitUntil { model.trashUnavailableReason == nil }
        return Fixture(model: model, store: try #require(model.store), trash: trash,
                       root: ScanModel.root(of: target).path)
    }

    /// Runs the duplicates search to its end, as "Cerca duplicati" does.
    private func findDuplicates(_ model: ScanModel) async throws -> DuplicateSearch {
        try #require(model.canSearchDuplicates)
        model.startDuplicateSearch()
        try await waitUntil { if case .found = model.duplicates { true } else { false } }
        return try found(model)
    }

    /// The search's result as the model shows it now.
    private func found(_ model: ScanModel) throws -> DuplicateSearch {
        guard case let .found(search) = model.duplicates else {
            Issue.record("no duplicates result: \(model.duplicates)")
            throw WaitTimedOut()
        }
        return search
    }

    /// Confirms the pending request as the sheet's "Sposta nel Cestino" does: the items and groups
    /// the request left, with the verdicts read right before, then the request is closed.
    private func confirmTrash(_ model: ScanModel) async throws -> TrashOutcome {
        let ids = try #require(model.pendingTrash)
        let groups = model.pendingDuplicateGroups
        let check = await model.trashVerdicts(ids)
        try #require(check.allowed == Set(ids), "not allowed: \(check.verdicts)")
        let outcome = await model.trash(ids, expectedVerdicts: check.verdicts, keeping: groups)
        model.pendingTrash = nil
        return outcome
    }
}
