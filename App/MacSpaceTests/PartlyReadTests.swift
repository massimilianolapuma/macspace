import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// A folder the scan read only in part (#85) carries its mark in the list (`ReadGap`), as the
/// scan's count says, and keeps it in the snapshot the next launch opens; a refresh that reads it
/// whole takes it off. Serialized: each test runs whole scans on the main actor, and waits on the
/// models' own work.
@Suite(.serialized) @MainActor
struct PartlyReadTests {
    /// The mark of the row named `name` in the model's list; nil when it has none, or no such row.
    private func mark(_ name: String, in model: ScanModel) -> ReadGap? {
        model.biggest.first { $0.name == name }.flatMap { ReadGap(flags: $0.flags) }
    }

    @Test func folderReadInPartKeepsItsMarkInTheListAndTheReopenedSnapshot() async throws {
        let folder = try ThrowawayFolder()
        try folder.file("part/p.bin", bytes: 4096)
        try folder.file("whole/w.bin", bytes: 4096)
        let target = ScanTarget.folder(folder.scanRoot)
        let root = ScanModel.root(of: target).path

        // An earlier launch: the file system leaves an entry out of `part`'s listing.
        let (model1, snapshots) = try makeModel(listing: { reader in
            { request throws(DirectoryReadError) in
                var listing = try reader(request)
                if request.path == root + "/part" { listing.isComplete = false }
                return listing
            }
        })
        model1.start(target)
        try await settle(model1)
        guard case let .done(summary) = model1.phase else {
            Issue.record("the scan did not end: \(model1.phase)")
            return
        }
        #expect(summary.partlyRead == 1 && summary.unreadable == 0)
        #expect(model1.biggest.map(\.name).sorted() == ["part", "whole"])
        #expect(mark("part", in: model1) == .partlyRead)
        #expect(mark("whole", in: model1) == nil)

        // This launch: the snapshot shows the folder as it was saved, mark included.
        let gate = GatedChangeHistory(answer: .folders([]))
        defer { gate.open() }
        let (model2, _) = try makeModel(history: gate, snapshots: snapshots)
        model2.open(target, scanIfMissing: false)
        try await waitUntil { model2.shownSnapshotDate != nil && !model2.biggest.isEmpty }
        #expect(mark("part", in: model2) == .partlyRead)
        #expect(mark("whole", in: model2) == nil)

        // The refresh reads a folder read in part from disk again, whatever the history says:
        // read whole this time, it loses the mark.
        try await waitUntil { gate.asked }
        gate.open()
        try await settle(model2)
        #expect(model2.shownSnapshotDate == nil)
        #expect(model2.biggest.map(\.name).sorted() == ["part", "whole"])
        #expect(mark("part", in: model2) == nil)
        guard case let .done(refreshed) = model2.phase else {
            Issue.record("the refresh did not end: \(model2.phase)")
            return
        }
        #expect(refreshed.partlyRead == 0)
        #expect(!gate.timedOut)
        withExtendedLifetime(folder) {}
    }
}
