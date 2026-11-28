import Darwin
import Foundation
import Synchronization
@testable import MacSpaceCore

/// Test double for `DiskActions`: records each path and renames the item into a fixture
/// "trash" folder instead of the real Trash.
final class RecordingDiskActions: DiskActions {
    let trash: String
    private let log = Mutex<[String]>([])

    /// Whether `evictLocalCopy` truncates the files (frees their data) or only records the call.
    let truncates: Bool

    init(trash: String, truncates: Bool = true) {
        self.trash = trash
        self.truncates = truncates
    }

    /// Paths passed to `moveToTrash`, in call order.
    var moved: [String] { log.withLock { $0 } }

    private let evictLog = Mutex<[String]>([])
    /// Paths passed to `evictLocalCopy`, in call order.
    var evicted: [String] { evictLog.withLock { $0 } }

    /// Records the path and truncates every regular file at or below it to 0 bytes, standing in
    /// for the local data the system would free.
    func evictLocalCopy(_ path: String) throws {
        evictLog.withLock { $0.append(path) }
        guard truncates else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw POSIXError(.ENOENT)
        }
        let files = isDirectory.boolValue
            ? (FileManager.default.enumerator(atPath: path)?.compactMap { $0 as? String }.map { path + "/" + $0 } ?? [])
            : [path]
        for file in files where (try? FileManager.default.attributesOfItem(atPath: file)[.type] as? FileAttributeType) == .typeRegular {
            guard truncate(file, 0) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    func moveToTrash(_ path: String) throws -> String? {
        log.withLock { $0.append(path) }
        let destination = trash + "/" + (path as NSString).lastPathComponent
        guard rename(path, destination) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return destination
    }
}
