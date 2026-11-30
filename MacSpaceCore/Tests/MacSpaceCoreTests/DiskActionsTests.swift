import Darwin
import Foundation
import Testing
@testable import MacSpaceCore

// MARK: - Paths as bytes

/// The URL handed to the system names the bytes the scan read: `URL(filePath:)` would decompose
/// an NFC name, naming a sibling on a volume that does not normalize (NFS, FUSE).
@Test func fileSystemURLKeepsTheBytes() {
    for path in ["/tmp/caf\u{E9}/r\u{E9}sum\u{E9}.txt", "/tmp/cafe\u{301}", "/tmp/plain name"] {
        let bytes = URL(fileSystemPath: path).withUnsafeFileSystemRepresentation { pointer in
            pointer.map { Array(UnsafeBufferPointer(start: UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self),
                                                    count: strlen($0))) }
        }
        #expect(bytes == Array(path.utf8), "\(path)")
    }
}
