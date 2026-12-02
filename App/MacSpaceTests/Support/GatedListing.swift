import Foundation
import MacSpaceCore

/// Holds a scan where it reads one folder (#92): wraps the reader the model picks
/// (`ScanDependencies.listing`) and, while armed, waits at `gate` before the read of `path`. The
/// wait ends as soon as the scan's task is cancelled, as the real read stops early then
/// (`DirectoryReader.read`), or when the test opens the gate; the read then goes on as given.
/// Use `defer { reads.gate.open() }` and assert `!reads.gate.timedOut`.
final class GatedListing: @unchecked Sendable {
    /// The folder whose read waits, as the scanner asks for it (`DirectoryRequest.path`).
    let path: String
    let gate: TestGate
    /// Guards `isArmed`.
    private let lock = NSLock()
    private var isArmed: Bool

    init(path: String, armed: Bool = true, timeout: Duration = .seconds(10)) {
        self.path = path
        self.isArmed = armed
        gate = TestGate(timeout: timeout)
    }

    /// From now on, the read of `path` waits (a scan run before, to set the test up, did not).
    func arm() {
        lock.withLock { isArmed = true }
    }

    /// `reader`, with the read of `path` held at the gate while armed.
    func wrap(_ reader: @escaping ListingReader) -> ListingReader {
        { [self] request throws(DirectoryReadError) in
            if request.path == path, lock.withLock({ isArmed }) {
                gate.pass(endsWhenCancelled: true)
            }
            return try reader(request)
        }
    }
}
