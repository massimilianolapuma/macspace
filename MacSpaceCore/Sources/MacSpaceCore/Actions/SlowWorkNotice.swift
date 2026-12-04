import Observation

/// Tells when work that holds a control (the Trash sheet's checks running again hold its move
/// button, #84) has run long enough to say so: `isShown` turns true once work has been running for
/// `delay`, and false when the last of it ends or the notice is cancelled. Work that ends sooner
/// shows nothing, so a quick check never flashes a line.
///
/// Work may overlap (`begin` and `end` are counted): the delay is the first one's, and the notice
/// stays until the last one ends. Work that starts after that waits for a delay of its own.
/// `isRunning` is the count alone: cancelling the notice never lets go of what waits for the work.
@MainActor @Observable
public final class SlowWorkNotice {
    /// How long work may run before the notice shows.
    nonisolated public static let defaultDelay: Duration = .milliseconds(500)

    /// Whether the work has been running for the delay, and still is.
    public private(set) var isShown = false
    /// Whether any work is running: what holds the control, shown or not.
    public var isRunning: Bool { running > 0 }

    /// Work begun and not ended.
    private var running = 0
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let wait: @MainActor (Duration) async -> Void
    /// The armed delay; ending the work or `cancel` cancels it, so one that wakes afterwards says
    /// nothing.
    @ObservationIgnored private var timer: Task<Void, Never>?

    /// - Parameters:
    ///   - delay: how long work may run before `isShown` turns true.
    ///   - wait: sleeps for the given duration; may return early when its task is cancelled.
    ///     Injected by tests.
    public init(delay: Duration = defaultDelay,
                wait: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.delay = delay
        self.wait = wait
    }

    /// Work starts; every call must be followed by one `end` (`during` pairs them).
    public func begin() {
        running += 1
        guard running == 1 else { return }
        timer = Task { [weak self, wait, delay] in
            await wait(delay)
            // Cancelled when the work ended or the notice was cancelled: nothing to say.
            guard let self, !Task.isCancelled else { return }
            isShown = true
        }
    }

    /// Runs `work` as work of the notice: begun before it, ended when it returns, however it does.
    /// What callers use, so no `begin` can be left without its `end` (a control held for good).
    public func during<T>(_ work: @MainActor () async -> T) async -> T {
        begin()
        defer { end() }
        return await work()
    }

    /// Work begun earlier ended. When it was the last, the notice goes.
    public func end() {
        guard running > 0 else { return }
        running -= 1
        if running == 0 { stop() }
    }

    /// Whoever showed the notice went away (the sheet closed): it goes at once, and the work running
    /// now never shows it. That work still counts until it ends (`isRunning`).
    public func cancel() {
        stop()
    }

    private func stop() {
        timer?.cancel()
        timer = nil
        if isShown { isShown = false }
    }
}
