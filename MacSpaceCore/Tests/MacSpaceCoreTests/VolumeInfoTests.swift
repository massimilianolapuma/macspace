import Foundation
import Testing
@testable import MacSpaceCore

/// `VolumeInfo` (#37): the owner's real `diskutil apfs list -plist` (2026-11-28), the startup disk's
/// container and a small one, with every key `parse` reads and their real values.
private let ownersContainers: Data = {
    func volume(_ id: String, _ name: String, _ roles: [String], _ bytes: Int64) -> [String: Any] {
        ["DeviceIdentifier": id, "Name": name, "Roles": roles, "CapacityInUse": bytes]
    }
    let plist: [String: Any] = ["Containers": [
        ["ContainerReference": "disk1", "CapacityCeiling": Int64(576_716_800), "CapacityFree": Int64(556_285_952),
         "Volumes": [volume("disk1s1", "iSCPreboot", ["Preboot"], 6_250_496),
                     volume("disk1s4", "Recovery", ["Recovery"], 20_480)]],
        ["ContainerReference": "disk3", "CapacityCeiling": Int64(994_610_155_520), "CapacityFree": Int64(277_737_693_184),
         "Volumes": [volume("disk3s1", "Macintosh HD", ["System"], 13_760_708_608),
                     volume("disk3s2", "Preboot", ["Preboot"], 10_191_888_384),
                     volume("disk3s3", "Recovery", ["Recovery"], 2_007_969_792),
                     volume("disk3s4", "Update", ["Update"], 23_183_360),
                     volume("disk3s5", "Data", ["Data"], 683_165_810_688),
                     volume("disk3s6", "VM", ["VM"], 7_516_217_344)]],
    ]]
    return try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
}()

private func parse(containers: Data?, snapshots: Data? = nil, device: String = "disk3s5") -> VolumeInfo {
    VolumeInfo.parse(containers: containers, snapshots: snapshots, device: device,
                     totalCapacity: 994_662_584_320, availableForImportantUsage: 299_700_000_000,
                     available: 277_700_000_000)
}

@Test func parseOwnersContainer() {
    let info = parse(containers: ownersContainers)
    #expect(info.parts.map(\.role) == [.data, .system, .preboot, .vm, .recovery, .rest])
    #expect(info.parts.map(\.bytes) == [683_165_810_688, 13_760_708_608, 10_191_888_384, 7_516_217_344,
                                        2_007_969_792, 23_183_360])
    #expect(info.parts[0].name == "Data")
    #expect(info.capacity == 994_610_155_520)
    let accounted = info.parts.reduce(UInt64(0)) { $0 + $1.bytes } + 277_737_693_184
    #expect(Double(accounted) / Double(info.capacity) > 0.99 && accounted <= info.capacity)
    // Free is the container's own: with the volumes it makes up the capacity. Finder's figure counts
    // the purgeable space as available too.
    #expect(info.free == 277_737_693_184)
    #expect(info.finderAvailable == 299_700_000_000)
    // The path row's "occupati": the volume's total less what Finder calls available.
    #expect(info.finderUsed == 994_662_584_320 - 299_700_000_000)
    #expect(info.purgeable == 22_000_000_000)
    #expect(info.used == info.capacity - info.free)
}

@Test func parseWithUnknownDeviceKeepsTheBasics() {
    let info = parse(containers: ownersContainers, device: "disk99s1")
    #expect(info.parts.isEmpty)
    #expect(info.capacity == 994_662_584_320 && info.free == 277_700_000_000)
    #expect(info.finderAvailable == 299_700_000_000)
}

@Test func parseWithoutDiskutilKeepsTheBasics() {
    for data in [nil, Data("x".utf8)] {
        let info = parse(containers: data)
        #expect(info.parts.isEmpty && info.capacity == 994_662_584_320 && info.snapshots == nil)
    }
}

@Test func purgeableClampsAtZero() {
    func info(important: UInt64, available: UInt64) -> VolumeInfo {
        VolumeInfo.parse(containers: nil, snapshots: nil, device: "x", totalCapacity: 100,
                         availableForImportantUsage: important, available: available)
    }
    #expect(info(important: 5, available: 10).purgeable == 0)
    #expect(info(important: 10, available: 5).purgeable == 5)
}

@Test func snapshotsParse() throws {
    func data(_ plist: Any) throws -> Data { try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) }
    #expect(parse(containers: nil, snapshots: try data(["Snapshots": [Any]()])).snapshots == [])
    let two = try data(["Snapshots": [["SnapshotName": "com.apple.TimeMachine.2026-11-28-120000.local"],
                                      ["SnapshotName": "com.apple.os.update-ABC"]]])
    #expect(parse(containers: nil, snapshots: two).snapshots
            == ["com.apple.TimeMachine.2026-11-28-120000.local", "com.apple.os.update-ABC"])
    #expect(parse(containers: nil, snapshots: Data("garbage".utf8)).snapshots == nil)
}

/// Live, on this Mac: the startup disk's Data volume is found in its container.
@Test func readsTheStartupDisk() throws {
    let info = try #require(VolumeInfo.read(volumeAt: "/System/Volumes/Data"))
    #expect(info.capacity > 0 && info.free <= info.capacity)
    #expect(info.parts.contains { $0.role == .data })
}


/// A command that does not end in time is stopped, and its answer dropped (review I2): the deadline
/// is one for all the calls of a read.
@Test func runStopsAtTheDeadline() {
    let start = ContinuousClock.now
    let output = VolumeInfo.run(executable: "/bin/sleep", ["5"], deadline: .now() + 0.3)
    #expect(output == nil)
    #expect(ContinuousClock.now - start < .seconds(2))
    // A deadline already past runs nothing.
    #expect(VolumeInfo.run(executable: "/bin/echo", ["x"], deadline: .now() - 1) == nil)
    // In time, its output.
    #expect(VolumeInfo.run(executable: "/bin/echo", ["x"], deadline: .now() + 5) == Data("x\n".utf8))
}

/// The popover lists the first `listedSnapshots` local snapshots and says how many more there are
/// (#82): "e altre N".
@Test func snapshotRowsStopAtTheLimit() {
    func names(_ count: Int) -> [String] { (0..<count).map { "snap-\($0)" } }
    #expect(VolumeInfo.listedSnapshots == 5)
    #expect(VolumeInfo.snapshotRows([]) == VolumeInfo.SnapshotRows(names: [], more: 0))
    #expect(VolumeInfo.snapshotRows(names(5)) == VolumeInfo.SnapshotRows(names: names(5), more: 0))
    #expect(VolumeInfo.snapshotRows(names(6)) == VolumeInfo.SnapshotRows(names: names(5), more: 1))
    #expect(VolumeInfo.snapshotRows(names(12)) == VolumeInfo.SnapshotRows(names: names(5), more: 7))
}
