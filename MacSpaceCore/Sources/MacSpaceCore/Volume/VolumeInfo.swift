import Darwin
import Foundation

/// Where a volume's space goes, as far as can be known without privileges (#37): the APFS
/// container it lives in, split by volume (`diskutil apfs list -plist`), the space macOS may
/// purge, and the local snapshots on the volume (`diskutil apfs listSnapshots -plist`; their sizes
/// are not available). Information only: nothing here is ever deleted.
public struct VolumeInfo: Sendable, Equatable {
    /// One volume of the container, or the small ones folded together.
    public struct Part: Sendable, Equatable {
        /// The volume's own name (empty for `.rest`).
        public var name: String
        public var role: Role
        public var bytes: UInt64
    }

    /// What a volume is for (its APFS role); `.other` is any other, by its name; `.rest` the
    /// volumes under `smallPart` folded together.
    public enum Role: String, Sendable {
        case data, system, preboot, recovery, vm, other, rest
    }

    /// The container's size, or the volume's total when its container is unknown.
    public var capacity: UInt64
    /// Space no volume uses: the container's free space (with the volumes it makes up the
    /// capacity), or the volume's available space when its container is unknown.
    public var free: UInt64
    /// What Finder shows as available: the free space plus what macOS may purge.
    public var finderAvailable: UInt64
    /// What Finder shows as used (the path row's "occupati"): the volume's total less
    /// `finderAvailable`.
    public var finderUsed: UInt64
    /// Space macOS may free by itself (caches, local snapshots): an estimate.
    public var purgeable: UInt64
    /// The container's volumes, largest first, the folded small ones last; empty when unknown.
    public var parts: [Part]
    /// The local snapshots on the volume, by name; nil when unknown.
    public var snapshots: [String]?

    /// What is not free.
    public var used: UInt64 { capacity > free ? capacity - free : 0 }

    /// Volumes smaller than this are folded into one `.rest` part: 100 MB.
    public static let smallPart: UInt64 = 100_000_000

    /// From `diskutil apfs list -plist` (`containers`) and `diskutil apfs listSnapshots -plist`
    /// (`snapshots`), for the volume whose BSD name is `device`, with the volume's own figures.
    /// Missing or malformed data, or a device in no container, leaves only those figures.
    public static func parse(containers: Data?, snapshots: Data?, device: String, totalCapacity: UInt64,
                             availableForImportantUsage: UInt64, available: UInt64) -> VolumeInfo {
        var info = VolumeInfo(capacity: totalCapacity, free: available, finderAvailable: availableForImportantUsage,
                              finderUsed: totalCapacity > availableForImportantUsage
                                  ? totalCapacity - availableForImportantUsage : 0,
                              purgeable: availableForImportantUsage > available ? availableForImportantUsage - available : 0,
                              parts: [], snapshots: snapshotNames(snapshots))
        guard let containers, let plist = try? PropertyListSerialization.propertyList(from: containers, format: nil),
              let list = (plist as? [String: Any])?["Containers"] as? [[String: Any]],
              let container = list.first(where: { container in
                  (container["Volumes"] as? [[String: Any]])?.contains { $0["DeviceIdentifier"] as? String == device } ?? false
              }) else { return info }
        if let ceiling = number(container["CapacityCeiling"]), ceiling > 0 { info.capacity = ceiling }
        if let free = number(container["CapacityFree"]), free <= info.capacity { info.free = free }
        var parts: [Part] = []
        var rest: UInt64 = 0
        for volume in container["Volumes"] as? [[String: Any]] ?? [] {
            let bytes = number(volume["CapacityInUse"]) ?? 0
            guard bytes >= smallPart else {
                rest &+= bytes
                continue
            }
            let roles = volume["Roles"] as? [String] ?? []
            parts.append(Part(name: volume["Name"] as? String ?? "", role: role(roles), bytes: bytes))
        }
        parts.sort { $0.bytes > $1.bytes }
        if rest > 0 { parts.append(Part(name: "", role: .rest, bytes: rest)) }
        info.parts = parts
        return info
    }

    /// The volume mounted at `path` (a path on it: its mount point is found), read now: its
    /// figures, and `diskutil`'s answers (all of them within `timeout`). Nil only when not even
    /// the volume's own figures can be read. Blocking: call it off the main actor.
    public static func read(volumeAt path: String, timeout: TimeInterval = 5) -> VolumeInfo? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(filePath: path).resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity else { return nil }
        let important = values.volumeAvailableCapacityForImportantUsage ?? Int64(available)
        var fs = statfs()
        let device: String
        if statfs(path, &fs) == 0 {
            let from = withUnsafeBytes(of: &fs.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            device = from.hasPrefix("/dev/") ? String(from.dropFirst(5)) : from
        } else {
            device = ""
        }
        // One deadline for both: a wedged disk service costs `timeout` once, not twice (review I2).
        let deadline = DispatchTime.now() + timeout
        let containers = run(executable: "/usr/sbin/diskutil", ["apfs", "list", "-plist"], deadline: deadline)
        let snapshots = run(executable: "/usr/sbin/diskutil", ["apfs", "listSnapshots", "-plist", path],
                            deadline: deadline)
        return parse(containers: containers, snapshots: snapshots, device: device,
                     totalCapacity: UInt64(clamping: total), availableForImportantUsage: UInt64(clamping: important),
                     available: UInt64(clamping: available))
    }

    // MARK: - Snapshot rows

    /// The local snapshots the popover lists, and how many more there are ("e altre N").
    public struct SnapshotRows: Sendable, Equatable {
        public var names: [String]
        public var more: Int
    }

    /// The most local snapshots the popover lists by name (#82).
    public static let listedSnapshots = 5

    /// The first `listedSnapshots` of `names`, and how many are left out.
    public static func snapshotRows(_ names: [String]) -> SnapshotRows {
        SnapshotRows(names: Array(names.prefix(listedSnapshots)), more: max(0, names.count - listedSnapshots))
    }

    // MARK: - Helpers

    private static func role(_ roles: [String]) -> Role {
        switch roles.first {
        case "Data": .data
        case "System": .system
        case "Preboot": .preboot
        case "Recovery": .recovery
        case "VM": .vm
        default: .other
        }
    }

    private static func number(_ value: Any?) -> UInt64? {
        switch value {
        case let n as NSNumber: n.int64Value >= 0 ? UInt64(n.int64Value) : nil
        case let n as Int: n >= 0 ? UInt64(n) : nil
        default: nil
        }
    }

    /// The snapshots' names from `listSnapshots -plist`; nil when the data is missing or malformed.
    private static func snapshotNames(_ data: Data?) -> [String]? {
        guard let data, let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let list = (plist as? [String: Any])?["Snapshots"] as? [[String: Any]] else { return nil }
        return list.compactMap { $0["SnapshotName"] as? String }
    }

    /// `executable` with `arguments`: its whole output when it exits 0 and its output is read by
    /// `deadline`; else nil (it is stopped). Never reads the output while it is still being read.
    static func run(executable: String, _ arguments: [String], deadline: DispatchTime) -> Data? {
        guard DispatchTime.now() < deadline else { return nil }
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return nil }
        // Read while it runs: a full pipe would otherwise stall it. The box is only read after the
        // reader signalled (`read`), so there is no data race (review I1).
        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let read = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.data = output.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }
        guard done.wait(timeout: deadline) == .success else {
            process.terminate()
            return nil
        }
        guard read.wait(timeout: deadline) == .success, process.terminationStatus == 0 else { return nil }
        return box.data
    }
}
