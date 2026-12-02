import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// What `RefreshCancelTests` holds work with: a gate that let work through too early, or never
/// ended on cancellation, would make those tests pass for the wrong reason, or hang.
struct TestGateTests {
    @Test func passWaitsForOpen() async throws {
        let gate = TestGate(timeout: .seconds(30))
        // Also when the test throws: nothing stays waiting at the gate.
        defer { gate.open() }
        // Off the test's own thread: `pass` blocks.
        let waiting = Task.detached { gate.pass() }
        try await waitUntil { gate.asked }
        let clock = ContinuousClock()
        let opened = clock.now
        gate.open()
        #expect(await waiting.value == .opened)
        // Promptly, long before the timeout.
        #expect(clock.now - opened < .seconds(2))
        #expect(!gate.timedOut)
        #expect(!gate.cancelled)
        // Open for good: a later pass does not wait.
        #expect(gate.pass() == .opened)
    }

    @Test(arguments: [false, true])
    func passOpensByItselfAfterItsTimeout(endsWhenCancelled: Bool) async {
        let gate = TestGate(timeout: .milliseconds(100))
        let clock = ContinuousClock()
        let began = clock.now
        // Off the test's own thread: `pass` blocks.
        let passage = await Task.detached { gate.pass(endsWhenCancelled: endsWhenCancelled) }.value
        let elapsed = clock.now - began
        #expect(passage == .timedOut)
        #expect(elapsed >= .milliseconds(100))
        #expect(elapsed < .seconds(2))
        #expect(gate.timedOut)
        #expect(!gate.cancelled)
    }

    @Test func passEndsWhenItsTaskIsCancelledOnlyWhenAsked() async throws {
        // Asked to: it ends at the cancellation, the gate staying closed.
        let gate = TestGate(timeout: .seconds(30))
        defer { gate.open() }
        let waiting = Task.detached { gate.pass(endsWhenCancelled: true) }
        try await waitUntil { gate.asked }
        let clock = ContinuousClock()
        let cancelledAt = clock.now
        waiting.cancel()
        #expect(await waiting.value == .cancelled)
        #expect(clock.now - cancelledAt < .seconds(2))
        #expect(gate.cancelled)
        #expect(!gate.timedOut)

        // Not asked to: a cancelled task waits on, for the gate's whole timeout here.
        let deaf = TestGate(timeout: .milliseconds(200))
        defer { deaf.open() }
        let held = Task.detached { deaf.pass() }
        try await waitUntil { deaf.asked }
        let began = clock.now
        held.cancel()
        #expect(await held.value == .timedOut)
        #expect(clock.now - began >= .milliseconds(100))
        #expect(!deaf.cancelled)
    }

    /// The history a cancelled query is tested with answers as the real one does: `.untrusted`
    /// when its task is cancelled, its own answer when let through.
    @Test func cancellableHistoryAnswersUntrustedWhenCancelled() async throws {
        let baseline = ChangeBaseline(eventID: 1, deviceUUIDs: [:])
        let history = CancellableChangeHistory(answer: .folders(["/x/a"]))
        defer { history.gate.open() }
        let query = Task.detached { history.changes(since: baseline, under: ["/x"], devices: [:], within: nil) }
        try await waitUntil { history.gate.asked }
        query.cancel()
        #expect(await query.value == ["/x": .untrusted])

        history.gate.open()
        #expect(history.changes(since: baseline, under: ["/x"], devices: [:], within: nil) == ["/x": .folders(["/x/a"])])
    }
}
