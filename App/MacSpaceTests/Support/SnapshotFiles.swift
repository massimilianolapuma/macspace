import Foundation
import MacSpaceCore

/// What a test's snapshot folder holds on disk.
enum SnapshotFiles {
    /// The files in `snapshots`, each with its inode; empty when the folder is not there. A save
    /// replaces its slot's file by a new one (written beside it, then renamed over it), so equal
    /// answers mean nothing was saved or deleted in between.
    static func inodes(in snapshots: SnapshotFolder) -> [String: UInt64] {
        let manager = FileManager.default
        let names = (try? manager.contentsOfDirectory(atPath: snapshots.url.path(percentEncoded: false))) ?? []
        var files: [String: UInt64] = [:]
        for name in names {
            let path = snapshots.url.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false)
            let inode = (try? manager.attributesOfItem(atPath: path))?[.systemFileNumber] as? NSNumber
            files[name] = inode?.uint64Value ?? 0
        }
        return files
    }
}
