import Foundation

/// Test double for `ScanDependencies.pause`: every wait the model starts is held until the test
/// ends it (`end`), in whatever order the test wants, so no test waits out a real delay or
/// depends on one. `end` runs the model's own code for the end of that wait before it returns:
/// what a test reads next is what that code left, with nothing to wait for in between.
@MainActor
final class HeldPauses {
    private var held: [(@MainActor () -> Void)?] = []
    /// How long each wait was asked to last, in the order they started.
    private(set) var asked: [Duration] = []

    /// How many waits have started.
    var started: Int { asked.count }

    /// `ScanDependencies.pause`: `then` is kept until `end` is called for this wait.
    func hold(_ duration: Duration, then: @escaping @MainActor () -> Void) {
        asked.append(duration)
        held.append(then)
    }

    /// Ends wait number `index` (0: the first one started): its time is up, and what the model
    /// does then has run when this returns. A wait ends once: nothing the second time.
    func end(_ index: Int) {
        guard held.indices.contains(index), let then = held[index] else { return }
        held[index] = nil
        then()
    }

    /// Ends every wait still held. Use `defer { pauses.endAll() }`: a wait still held keeps its
    /// model alive.
    func endAll() {
        for index in held.indices { end(index) }
    }
}
