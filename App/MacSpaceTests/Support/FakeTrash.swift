import Darwin
import Foundation
import MacSpaceCore
import Synchronization

/// Test double for `DiskActions`, as the core tests' `RecordingDiskActions`: records each path
/// and renames the item into a folder of the test's instead of the real Trash. It removes no
/// local copy: `evictLocalCopy` throws. With a `gate`, each move waits there first, so a test can
/// act while a move runs (`defer { gate.open() }`, and assert `!gate.timedOut`).
final class FakeTrash: DiskActions {
    let trash: URL
    private let gate: TestGate?
    private let log = Mutex<[String]>([])

    /// `trash` must exist, on the volume of what is moved (`ThrowawayFolder.trash`).
    init(trash: URL, gate: TestGate? = nil) {
        self.trash = trash
        self.gate = gate
    }

    /// Paths passed to `moveToTrash`, in call order.
    var moved: [String] { log.withLock { $0 } }

    func moveToTrash(_ path: String) throws -> String? {
        log.withLock { $0.append(path) }
        gate?.pass()
        let destination = trash.appending(path: (path as NSString).lastPathComponent).path(percentEncoded: false)
        guard rename(path, destination) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return destination
    }

    func evictLocalCopy(_ path: String) throws {
        throw POSIXError(.ENOTSUP)
    }
}
