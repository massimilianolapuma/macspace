import Foundation

/// Test double for `ScanDependencies.pause`: every wait the model starts is held until the test
/// ends it (`end`), in whatever order the test wants, so no test waits out a real delay or
/// depends on one. Use `defer { pauses.endAll() }`: a wait still held keeps its model alive.
@MainActor
final class HeldPauses {
    private var held: [CheckedContinuation<Void, Never>?] = []
    /// How long each wait was asked to last, in the order they started.
    private(set) var asked: [Duration] = []
    /// How many waits have ended, their model's code after them included: that code runs on the
    /// main actor in the same turn as the wait's end, before anything else reads this.
    private(set) var ended = 0

    /// How many waits have started.
    var started: Int { asked.count }

    /// `ScanDependencies.pause`: held until `end` is called for it.
    func wait(_ duration: Duration) async {
        asked.append(duration)
        await withCheckedContinuation { held.append($0) }
        ended += 1
    }

    /// Ends wait number `index` (0: the first one started): its time has run out.
    func end(_ index: Int) {
        guard held.indices.contains(index), let continuation = held[index] else { return }
        held[index] = nil
        continuation.resume()
    }

    /// Ends every wait still held.
    func endAll() {
        for index in held.indices { end(index) }
    }
}
