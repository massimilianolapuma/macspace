import CryptoKit
import Darwin
import Foundation

/// Why bytes are not a `SavedScan`.
public enum SavedScanError: Error, Equatable {
    /// Too short, or the magic is not there: not a snapshot at all.
    case notASnapshot
    /// A snapshot of another format version.
    case unsupportedVersion(UInt32)
    /// The checksum or the structure does not hold: truncated, altered or inconsistent.
    case damaged
}

/// The binary format, version 2, little-endian:
///
///     "MSPSNAP\0" · version (UInt32) · header · tree · side tables · SHA-256 of all that (32 bytes)
///
/// The header holds the target, the scan start, Full Disk Access and the baseline; the tree, each
/// of `FileTree.Storage`'s arrays as a count (UInt64) and its raw bytes; strings as a byte count
/// and UTF-8. Decoding checks the magic, the version and the checksum, then that the arrays fit
/// together (`FileTree.Storage.isConsistent`), so a tree built from them can never trap or loop,
/// and that every name is one a directory entry can have (`hasEntryNames`).
///
/// The checksum only catches damage: anyone running as the user can rewrite the file and its
/// checksum. A snapshot is shown as it is, but a refresh marks the listings it takes from one
/// (`DirectoryListing.isFromSnapshot`) and `trash` reads those folders from disk (#61).
extension SavedScan {
    /// 2: firmlinked folders carry the inode of the folder they lead to (#46); version 1 recorded
    /// the system volume's placeholder, which made every move below `/Users` look changed.
    public static let formatVersion: UInt32 = 2
    static let magic = Data("MSPSNAP\0".utf8)

    /// The format in memory (tests, small scans); saving streams it instead (`write(to:)`).
    public func encoded() -> Data {
        var data = Data()
        var w = Writer { data.append(contentsOf: $0) }
        try! encode(into: &w)   // appending to memory never throws
        try! w.finish()
        return data
    }

    /// Writes the format to a new file at `url` (replacing one there), readable by the user alone.
    public func write(to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        try write(toDescriptor: fd)
    }

    /// Writes the format to an open file, streaming it: no copy of the whole snapshot is ever
    /// held in memory (it is hundreds of MB for a whole disk).
    func write(toDescriptor fd: Int32, maxWrite: Int = maxWrite) throws {
        var pending = Data()
        pending.reserveCapacity(Self.chunk)
        func flush(_ bytes: UnsafeRawBufferPointer) throws {
            try Self.writeAll(bytes, maxWrite: maxWrite) { Darwin.write(fd, $0, $1) }
        }
        var w = Writer { bytes in
            if pending.count + bytes.count > Self.chunk {
                try pending.withUnsafeBytes { try flush($0) }
                pending.removeAll(keepingCapacity: true)
            }
            // A big array goes straight to the file, without a copy.
            if bytes.count >= Self.chunk { try flush(bytes) } else { pending.append(contentsOf: bytes) }
        }
        try encode(into: &w)
        try w.finish()
        try pending.withUnsafeBytes { try flush($0) }
    }

    /// Writes are gathered up to this many bytes.
    private static let chunk = 1 << 20

    /// The most bytes one `write` is given.
    static let maxWrite = 1 << 30

    /// Hands all of `bytes` to `write` (`Darwin.write` on a file), at most `maxWrite` per call,
    /// going on after a short write and retrying `EINTR`; any other failure throws its `errno`.
    static func writeAll(_ bytes: UnsafeRawBufferPointer, maxWrite: Int,
                         _ write: (UnsafeRawPointer, Int) -> Int) throws {
        var offset = 0
        while offset < bytes.count {
            // macOS refuses one write of more than INT_MAX bytes (EINVAL).
            let n = write(bytes.baseAddress! + offset, min(bytes.count - offset, maxWrite))
            if n < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            offset += n
        }
    }

    /// Everything but the checksum, which `Writer.finish` appends.
    private func encode(into w: inout Writer) throws {
        try w.raw(Self.magic)
        try w.put(Self.formatVersion)
        switch target {
        case .startupDisk: try w.put(UInt8(0))
        case let .folder(path):
            try w.put(UInt8(1))
            try w.put(path)
        }
        try w.put(startedAt)
        try w.put(UInt8(hadFullDiskAccess ? 1 : 0))
        if let baseline {
            try w.put(UInt8(1))
            try w.put(baseline.eventID)
            let devices = baseline.deviceUUIDs.sorted { $0.key < $1.key }
            try w.put(UInt64(devices.count))
            for (device, uuid) in devices {
                try w.put(device)
                try w.put(uuid)
            }
        } else {
            try w.put(UInt8(0))
        }
        try w.put(tree.rootPath)
        try w.put(tree.parents)
        try w.put(tree.firstChildren)
        try w.put(tree.nextSiblings)
        try w.put(tree.sizes)
        try w.put(ContiguousArray(tree.kinds.map(\.rawValue)))
        try w.put(ContiguousArray(tree.flags.map(\.rawValue)))
        try w.put(tree.nameBytes)
        try w.put(tree.nameEnds)
        try w.put(tree.categories)
        try w.put(tree.lastUsed)
        try w.put(tree.dirSlots)
        try w.put(tree.categoryBytes)
        try w.put(tree.inodes)
        try w.put(tree.dirDevices)
        try w.put(UInt64(hardLinks.count))
        for link in hardLinks {
            try w.put(link.device)
            try w.put(link.inode)
            try w.put(ContiguousArray(link.links))
            try w.put(link.counted ?? -1)
        }
        try w.put(ContiguousArray(installerIDs))
        try w.put(ContiguousArray(unverifiedDirectories))
        try w.put(ContiguousArray(scanDevices))
    }

    /// The target an encoded snapshot names, read from its header alone (no checksum, nothing
    /// past it): which slot's snapshot it is, without hashing or decoding hundreds of MB. Nil when
    /// the bytes do not begin as a snapshot of this format. Says nothing of whether the rest holds.
    static func storedTarget(of data: Data) -> Target? {
        let digestSize = SHA256.byteCount
        guard data.count >= Self.magic.count + 4 + digestSize, data.prefix(Self.magic.count) == Self.magic else {
            return nil
        }
        var r = Reader(data: data, end: data.count - digestSize)
        r.offset = data.startIndex + Self.magic.count
        do throws(SavedScanError) {
            guard try r.get() as UInt32 == Self.formatVersion else { return nil }
            switch try r.get() as UInt8 {
            case 0: return .startupDisk
            case 1: return .folder(path: try r.string())
            default: return nil
            }
        } catch {
            return nil
        }
    }

    public init(decoding data: Data) throws(SavedScanError) {
        let digestSize = SHA256.byteCount
        guard data.count >= Self.magic.count, data.prefix(Self.magic.count) == Self.magic else { throw .notASnapshot }
        var r = Reader(data: data, end: data.count)
        r.offset = data.startIndex + Self.magic.count
        let version: UInt32 = try r.get()
        guard version == Self.formatVersion else { throw .unsupportedVersion(version) }
        guard data.count >= Self.magic.count + 4 + digestSize else { throw .damaged }
        let bodyEnd = data.endIndex - digestSize
        guard Data(SHA256.hash(data: data[data.startIndex..<bodyEnd])) == data[bodyEnd...] else { throw .damaged }
        r.end = bodyEnd

        let target: Target
        switch try r.get() as UInt8 {
        case 0: target = .startupDisk
        case 1: target = .folder(path: try r.string())
        default: throw .damaged
        }
        let startedAt: UInt32 = try r.get()
        let access: UInt8 = try r.get()
        guard access <= 1 else { throw .damaged }
        var baseline: ChangeBaseline?
        switch try r.get() as UInt8 {
        case 0: break
        case 1:
            let eventID: UInt64 = try r.get()
            let count = try r.count()
            var uuids: [Int32: String] = [:]
            for _ in 0..<count { uuids[try r.get()] = try r.string() }
            baseline = ChangeBaseline(eventID: eventID, deviceUUIDs: uuids)
        default: throw .damaged
        }
        let rootPath = try r.string()
        let parents: ContiguousArray<Int32> = try r.array()
        let firstChildren: ContiguousArray<Int32> = try r.array()
        let nextSiblings: ContiguousArray<Int32> = try r.array()
        let sizes: ContiguousArray<UInt64> = try r.array()
        let kindBytes: ContiguousArray<UInt8> = try r.array()
        let flagBytes: ContiguousArray<UInt8> = try r.array()
        let nameBytes: ContiguousArray<UInt8> = try r.array()
        let nameEnds: ContiguousArray<UInt32> = try r.array()
        let categories: ContiguousArray<UInt8> = try r.array()
        let lastUsed: ContiguousArray<UInt32> = try r.array()
        let dirSlots: ContiguousArray<Int32> = try r.array()
        let categoryBytes: ContiguousArray<UInt64> = try r.array()
        let inodes: ContiguousArray<UInt64> = try r.array()
        let dirDevices: ContiguousArray<Int32> = try r.array()
        var kinds = ContiguousArray<NodeKind>()
        kinds.reserveCapacity(kindBytes.count)
        for raw in kindBytes {
            guard let kind = NodeKind(rawValue: raw) else { throw .damaged }
            kinds.append(kind)
        }
        let tree = FileTree.Storage(
            rootPath: rootPath, parents: parents, firstChildren: firstChildren, nextSiblings: nextSiblings,
            sizes: sizes, kinds: kinds, flags: ContiguousArray(flagBytes.map { NodeFlags(rawValue: $0) }),
            nameBytes: nameBytes, nameEnds: nameEnds, categories: categories, lastUsed: lastUsed, dirSlots: dirSlots,
            categoryBytes: categoryBytes, inodes: inodes, dirDevices: dirDevices)
        guard tree.isConsistent, tree.hasEntryNames else { throw .damaged }

        let nodes = tree.count
        func node(_ id: NodeID) -> Bool { id >= 0 && Int(id) < nodes }
        var hardLinks: [HardLink] = []
        for _ in 0..<(try r.count()) {
            let device: Int32 = try r.get()
            let inode: UInt64 = try r.get()
            let links = Array(try r.array() as ContiguousArray<NodeID>)
            let counted: NodeID = try r.get()
            guard !links.isEmpty, links.allSatisfy({ node($0) && tree.kinds[Int($0)] != .directory }),
                  counted == -1 || links.contains(counted) else { throw .damaged }
            hardLinks.append(HardLink(device: device, inode: inode, links: links, counted: counted == -1 ? nil : counted))
        }
        let installers = Array(try r.array() as ContiguousArray<NodeID>)
        let unverified = Array(try r.array() as ContiguousArray<NodeID>)
        let devices = Array(try r.array() as ContiguousArray<Int32>)
        guard installers.allSatisfy(node), unverified.allSatisfy(node), r.offset == r.end else { throw .damaged }

        self.init(target: target, startedAt: startedAt, hadFullDiskAccess: access == 1, baseline: baseline,
                  tree: tree, hardLinks: hardLinks, installerIDs: installers, unverifiedDirectories: unverified,
                  scanDevices: devices)
    }
}

extension FileTree.Storage {
    /// Whether a `FileTree` built from these arrays is sound: every per-node array has one entry per
    /// node; the root is node 0, a directory with slot 0; every other node's parent comes before it
    /// and is a directory; child lists only link a parent's own children, in strictly decreasing IDs
    /// (as `addChild` builds them), so walking them always ends; names tile the arena; kinds and
    /// slots agree (directories own distinct slots, nothing else has one); per-slot tables have one
    /// row per slot; categories are known.
    /// Whether a tree of `n` nodes can be decoded: as many as `addChild` allows (`Limits.fieldWidths`).
    static func accepts(nodeCount n: Int) -> Bool { n >= 1 && n <= FileTree.Limits.fieldWidths.nodes }

    var isConsistent: Bool {
        let n = parents.count
        guard Self.accepts(nodeCount: n),
              [firstChildren.count, nextSiblings.count, sizes.count, kinds.count, flags.count, nameEnds.count,
               categories.count, lastUsed.count, dirSlots.count, inodes.count].allSatisfy({ $0 == n })
        else { return false }
        let slots = dirDevices.count
        let categoryCount = FileCategory.allCases.count
        guard categoryBytes.count == slots * categoryCount, parents[0] == -1, kinds[0] == .directory,
              dirSlots[0] == 0 else { return false }
        var slotSeen = [Bool](repeating: false, count: slots)
        var previousEnd: UInt32 = 0
        for i in 0..<n {
            let parent = parents[i]
            if i > 0 {
                guard parent >= 0, Int(parent) < i, kinds[Int(parent)] == .directory else { return false }
            }
            let first = firstChildren[i]
            guard first == -1 || (Int(first) > i && Int(first) < n && parents[Int(first)] == Int32(i)) else { return false }
            let next = nextSiblings[i]
            guard next == -1 || (i > 0 && next > 0 && Int(next) < i && parents[Int(next)] == parent) else { return false }
            guard nameEnds[i] >= previousEnd else { return false }
            previousEnd = nameEnds[i]
            guard Int(categories[i]) < categoryCount else { return false }
            let slot = dirSlots[i]
            if kinds[i] == .directory {
                guard slot >= 0, Int(slot) < slots, !slotSeen[Int(slot)] else { return false }
                slotSeen[Int(slot)] = true
            } else {
                guard slot == -1 else { return false }
            }
        }
        return Int(previousEnd) == nameBytes.count && slotSeen.allSatisfy { $0 }
    }
}

extension FileTree.Storage {
    /// Whether every node but the root has a name a directory entry can have: not empty, not `.`
    /// or `..`, without `/` or NUL (#61). A tree built by a scan never holds another; one read
    /// from a snapshot could otherwise name a path outside its folder, or a folder twice. The
    /// root's name is a display name, never part of a path (`rootPath` is). Call only when
    /// `isConsistent`: the name ends must tile the arena.
    var hasEntryNames: Bool {
        nameBytes.withUnsafeBufferPointer { bytes in
            var start = Int(nameEnds[0])
            for i in 1..<parents.count {
                let end = Int(nameEnds[i])
                defer { start = end }
                let length = end - start
                guard length > 0 else { return false }
                var dots = 0
                for byte in bytes[start..<end] {
                    if byte == UInt8(ascii: "/") || byte == 0 { return false }
                    if byte == UInt8(ascii: ".") { dots += 1 }
                }
                if length <= 2, dots == length { return false }
            }
            return true
        }
    }
}

/// Hands little-endian values to `sink`, hashing everything it hands over; `finish` then hands
/// over the SHA-256 of it all.
private struct Writer {
    private var hasher = SHA256()
    private let sink: (UnsafeRawBufferPointer) throws -> Void

    init(sink: @escaping (UnsafeRawBufferPointer) throws -> Void) { self.sink = sink }

    mutating func raw(_ bytes: UnsafeRawBufferPointer) throws {
        hasher.update(bufferPointer: bytes)
        try sink(bytes)
    }

    mutating func raw(_ data: Data) throws {
        try data.withUnsafeBytes { try raw($0) }
    }

    mutating func put<T: FixedWidthInteger>(_ value: T) throws {
        try withUnsafeBytes(of: value.littleEndian) { try raw($0) }
    }

    mutating func put(_ string: String) throws {
        let bytes = Array(string.utf8)
        try put(UInt64(bytes.count))
        try bytes.withUnsafeBytes { try raw($0) }
    }

    mutating func put<T: FixedWidthInteger>(_ array: ContiguousArray<T>) throws {
        try put(UInt64(array.count))
        if T.self == UInt8.self || (1 as T).littleEndian == 1 {   // little-endian host: raw bytes as they are
            try array.withUnsafeBytes { try raw($0) }
        } else {
            for value in array { try put(value) }
        }
    }

    /// Hands over the checksum.
    mutating func finish() throws {
        let digest = hasher.finalize()
        try digest.withUnsafeBytes { try sink($0) }
    }
}

/// Reads what `Writer` wrote, never past `end`.
private struct Reader {
    let data: Data
    var offset: Data.Index
    var end: Data.Index

    init(data: Data, end: Int) {
        self.data = data
        offset = data.startIndex
        self.end = data.startIndex + end
    }

    mutating func bytes(_ count: Int) throws(SavedScanError) -> Data {
        guard count >= 0, end - offset >= count else { throw .damaged }
        defer { offset += count }
        return data[offset..<(offset + count)]
    }

    mutating func get<T: FixedWidthInteger>() throws(SavedScanError) -> T {
        let raw = try bytes(MemoryLayout<T>.size)
        var value: T = 0
        withUnsafeMutableBytes(of: &value) { $0.copyBytes(from: raw) }
        return T(littleEndian: value)
    }

    /// An element count, which must fit in what is left.
    mutating func count() throws(SavedScanError) -> Int {
        let raw: UInt64 = try get()
        guard raw <= UInt64(end - offset) else { throw .damaged }
        return Int(raw)
    }

    mutating func string() throws(SavedScanError) -> String {
        String(decoding: try bytes(try count()), as: UTF8.self)
    }

    mutating func array<T: FixedWidthInteger>() throws(SavedScanError) -> ContiguousArray<T> {
        let count = try count()
        let raw = try bytes(count * MemoryLayout<T>.size)
        var array = ContiguousArray<T>(repeating: 0, count: count)
        array.withUnsafeMutableBytes { $0.copyBytes(from: raw) }
        if (1 as T).littleEndian != 1 {
            for i in array.indices { array[i] = T(littleEndian: array[i]) }
        }
        return array
    }
}
