import MacSpaceCore

/// A `FakeChangeHistory` whose `changes` waits as the real history's query does
/// (`SystemChangeHistory.wait`, #81): until the test calls `gate.open()`, or until the task that
/// asks is cancelled, when it answers `.untrusted` at once. `GatedChangeHistory` does not look at
/// its task: it holds a cancelled refresh until `open()`.
struct CancellableChangeHistory: ChangeHistory {
    var start: ChangeBaseline? = ChangeBaseline(eventID: 1, deviceUUIDs: [:])
    var answer: PathChanges = .folders([])
    /// `asked`, `cancelled`, `timedOut` and `open()` are the gate's.
    let gate: TestGate

    init(answer: PathChanges = .folders([]), timeout: Duration = .seconds(30)) {
        self.answer = answer
        gate = TestGate(timeout: timeout)
    }

    func baseline(devices: Set<Int32>) -> ChangeBaseline? { start }

    func changes(since baseline: ChangeBaseline, under paths: [String], devices: [String: Int32],
                 within scope: String?) -> [String: PathChanges] {
        let passage = gate.pass(endsWhenCancelled: true)
        let answer = passage == .cancelled ? PathChanges.untrusted : answer
        return Dictionary(paths.map { ($0, answer) }, uniquingKeysWith: { a, _ in a })
    }
}
