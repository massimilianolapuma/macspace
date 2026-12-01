import Foundation
import MacSpaceCore

/// A `FakeChangeHistory` whose `changes` waits until the test calls `open()`: the model's refresh
/// stays where it asks the history what changed, for a test to act meanwhile. The gate also opens
/// by itself after `timeout`, so a test that fails before `open()` cannot hang the run.
final class GatedChangeHistory: ChangeHistory, @unchecked Sendable {
    let start: ChangeBaseline?
    let answer: PathChanges
    private let timeout: Duration
    /// Guards `isOpen`, `wasAsked` and `didTimeOut`.
    private let gate = NSCondition()
    private var isOpen = false
    private var wasAsked = false
    private var didTimeOut = false

    init(start: ChangeBaseline? = ChangeBaseline(eventID: 1, deviceUUIDs: [:]), answer: PathChanges = .folders([]),
         timeout: Duration = .seconds(10)) {
        self.start = start
        self.answer = answer
        self.timeout = timeout
    }

    /// Whether `changes` has been called: the refresh has reached the gate (or passed it).
    var asked: Bool { gate.withLock { wasAsked } }

    /// Whether a `changes` call answered because `timeout` passed, not because of `open()`: the
    /// test did not hold the refresh for as long as it meant to.
    var timedOut: Bool { gate.withLock { didTimeOut } }

    /// Lets every `changes` call, waiting or still to come, answer.
    func open() {
        gate.withLock {
            isOpen = true
            gate.broadcast()
        }
    }

    func baseline(devices: Set<Int32>) -> ChangeBaseline? { start }

    func changes(since baseline: ChangeBaseline, under paths: [String], devices: [String: Int32],
                 within scope: String?) -> [String: PathChanges] {
        let deadline = Date.now + TimeInterval(timeout.components.seconds)
            + TimeInterval(timeout.components.attoseconds) / 1e18
        gate.withLock {
            wasAsked = true
            // `wait` is false once the deadline has passed: the gate then stays open.
            while !isOpen {
                if !gate.wait(until: deadline) {
                    isOpen = true
                    didTimeOut = true
                }
            }
        }
        return Dictionary(paths.map { ($0, answer) }, uniquingKeysWith: { a, _ in a })
    }
}
