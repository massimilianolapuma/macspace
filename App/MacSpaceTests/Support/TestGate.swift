import Foundation

/// Where a test holds work that runs off the main actor: `pass()` waits until the test calls
/// `open()`. The gate also opens by itself after `timeout`, so a test that fails before `open()`
/// cannot hang the run. Use `defer { gate.open() }` and assert `!gate.timedOut`.
final class TestGate: @unchecked Sendable {
    /// How a `pass()` ended.
    enum Passage: Sendable {
        /// The test opened the gate.
        case opened
        /// The task waiting was cancelled (`endsWhenCancelled`).
        case cancelled
        /// `timeout` passed: the test did not hold the work for as long as it meant to.
        case timedOut
    }

    /// How often a wait that ends on cancellation looks for it.
    static let cancelCheck: TimeInterval = 0.005

    private let timeout: Duration
    /// Guards the four below.
    private let gate = NSCondition()
    private var isOpen = false
    private var wasAsked = false
    private var didTimeOut = false
    private var wasCancelled = false

    init(timeout: Duration = .seconds(10)) {
        self.timeout = timeout
    }

    /// Whether `pass` has been called: the work has reached the gate (or passed it).
    var asked: Bool { gate.withLock { wasAsked } }

    /// Whether a `pass` ended because `timeout` passed, not because of `open()`.
    var timedOut: Bool { gate.withLock { didTimeOut } }

    /// Whether a `pass` ended because its task was cancelled.
    var cancelled: Bool { gate.withLock { wasCancelled } }

    /// Lets every `pass`, waiting or still to come, through.
    func open() {
        gate.withLock {
            isOpen = true
            gate.broadcast()
        }
    }

    /// Waits at the gate. With `endsWhenCancelled`, as the real history query does
    /// (`SystemChangeHistory.wait`): it also ends, the gate staying closed, as soon as the task it
    /// runs in is cancelled (looked for every `cancelCheck`).
    @discardableResult
    func pass(endsWhenCancelled: Bool = false) -> Passage {
        let deadline = Date.now + TimeInterval(timeout.components.seconds)
            + TimeInterval(timeout.components.attoseconds) / 1e18
        return gate.withLock {
            wasAsked = true
            while !isOpen {
                if endsWhenCancelled, Task.isCancelled {
                    wasCancelled = true
                    return .cancelled
                }
                let slice = endsWhenCancelled ? min(deadline, Date.now + Self.cancelCheck) : deadline
                // `wait` is false once `slice` has passed; at the deadline the gate then stays open.
                if !gate.wait(until: slice), slice == deadline {
                    isOpen = true
                    didTimeOut = true
                    return .timedOut
                }
            }
            return .opened
        }
    }
}
