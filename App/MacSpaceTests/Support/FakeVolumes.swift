import MacSpaceCore
import Synchronization

/// The mounted volumes a test says there are, in place of `MountedVolume.read()`: no real volume
/// is read. A test changes the list as the system would (a volume comes, goes, is renamed), then
/// tells the model, which reads it again off the main actor.
final class FakeVolumes: Sendable {
    private struct State {
        var volumes: [MountedVolume]
        var reads = 0
    }

    private let state: Mutex<State>

    init(_ volumes: [MountedVolume] = []) {
        state = Mutex(State(volumes: volumes))
    }

    /// What is mounted from now on.
    func set(_ volumes: [MountedVolume]) {
        state.withLock { $0.volumes = volumes }
    }

    /// How many times the list was read.
    var reads: Int { state.withLock { $0.reads } }

    /// The model's reader (`TargetModel.init(scan:readVolumes:memory:)`).
    func read() -> [MountedVolume] {
        state.withLock {
            $0.reads += 1
            return $0.volumes
        }
    }
}
