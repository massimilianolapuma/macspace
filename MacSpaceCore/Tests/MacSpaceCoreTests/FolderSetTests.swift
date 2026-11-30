import Testing
@testable import MacSpaceCore

/// The one-bit-per-folder set behind `ScanStore.snapshotListings` (#61).
@Test func folderSetCountsWhatItHolds() {
    var set = FolderSet()
    #expect(set.isEmpty && !set.contains(0) && !set.contains(-1))
    set.insert(130)
    set.insert(130)
    set.insert(0)
    #expect(set.count == 2 && set.contains(130) && set.contains(0) && !set.contains(129))
    set.remove(130)
    set.remove(130)
    set.remove(5000)
    #expect(set.count == 1 && !set.contains(130))
}

@Test func folderSetOfEverySlotEndsAtTheLast() {
    for slots in [0, 1, 63, 64, 65, 200] {
        var all = FolderSet(all: slots)
        #expect(all.count == slots)
        #expect((0..<slots).allSatisfy(all.contains), "\(slots)")
        #expect(!all.contains(slots), "\(slots)")
        if slots > 0 {
            all.remove(slots - 1)
            #expect(all.count == slots - 1 && !all.contains(slots - 1))
        }
    }
}
