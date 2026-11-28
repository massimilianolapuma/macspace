import Synchronization

/// Finds identical files among candidates (#42): grouped by data length, then by a hash of their
/// first and last 64 KiB, then by a SHA-256 of all their data. Runs on the caller's task, off any
/// actor, a few files at a time.
public enum DuplicateFinder {
    /// Files hashed at once.
    public static let readers = 4

    private struct Item: Sendable {
        let candidate: DuplicateCandidate
        let record: FileAttributes
    }

    private struct Key: Hashable {
        let length: UInt64
        let hash: [UInt8]
    }

    /// The groups of identical files among `candidates`. A candidate that is gone, no longer a
    /// regular file or no longer the scanned file drops out; one that cannot be read drops out and
    /// counts in `unreadable`; one that changes while it is read drops out. Cancelling the task
    /// returns what the full hashes confirmed by then, marked `wasCancelled`.
    public static func find(_ candidates: [DuplicateCandidate], home: String, reader: any FileContentReader,
                            progress: @escaping @Sendable (DuplicateProgress) -> Void) async -> DuplicateSearch {
        var items: [Item] = []
        for candidate in candidates {
            if Task.isCancelled { return DuplicateSearch(groups: [], unreadable: 0, wasCancelled: true) }
            guard let record = reader.attributes(candidate.path), record.inode == candidate.inode else { continue }
            items.append(Item(candidate: candidate, record: record))
        }
        let byLength = Dictionary(grouping: items, by: \.record.length).values.filter { $0.count > 1 }.flatMap { $0 }

        let partialTotal = byLength.reduce(0) { $0 + SystemFileContentReader.bytesRead(length: $1.record.length, partial: true) }
        let fullBound = byLength.reduce(0) { $0 + $1.record.length }
        let meter = Meter(total: partialTotal + fullBound, report: progress)
        meter.report()

        var unreadable = 0
        let partial = await hashAll(byLength, partial: true, reader: reader, meter: meter, unreadable: &unreadable)
        let survivors = Dictionary(grouping: partial, by: \.key).values.filter { $0.count > 1 }.flatMap { $0 }.map(\.item)

        meter.setTotal(partialTotal + survivors.reduce(0) { $0 + $1.record.length })
        let full = await hashAll(survivors, partial: false, reader: reader, meter: meter, unreadable: &unreadable)

        let groups = Dictionary(grouping: full, by: \.key).values.filter { $0.count > 1 }.map { members in
            DuplicateGroup(length: members[0].item.record.length, copies: members.map { member in
                let c = member.item.candidate
                return DuplicateCopy(node: c.node, path: c.path, record: member.item.record, level: c.level,
                                     inProject: c.inProject)
            }, home: home)
        }
        return DuplicateSearch(groups: groups, unreadable: unreadable, wasCancelled: Task.isCancelled)
    }

    /// Hashes `items`, `readers` at a time; returns those hashed, with their key.
    private static func hashAll(_ items: [Item], partial: Bool, reader: any FileContentReader, meter: Meter,
                                unreadable: inout Int) async -> [(item: Item, key: Key)] {
        var hashed: [(item: Item, key: Key)] = []
        await withTaskGroup(of: (Int, Result<[UInt8], ReadFailure>).self) { group in
            var next = 0
            func start() {
                guard next < items.count, !Task.isCancelled else { return }
                let index = next
                let item = items[index]
                next += 1
                group.addTask {
                    do throws(ReadFailure) {
                        let hash = try reader.hash(item.candidate.path, partial: partial, expected: item.record) {
                            meter.add($0)
                        }
                        return (index, .success(hash))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            for _ in 0..<readers { start() }
            while let (index, result) = await group.next() {
                switch result {
                case let .success(hash):
                    hashed.append((items[index], Key(length: items[index].record.length, hash: hash)))
                case .failure(.unreadable):
                    unreadable += 1
                case .failure:
                    break
                }
                start()
            }
        }
        return hashed
    }

    /// Bytes read so far, reported from any reader.
    private final class Meter: Sendable {
        private let state: Mutex<DuplicateProgress>
        private let sink: @Sendable (DuplicateProgress) -> Void

        init(total: UInt64, report: @escaping @Sendable (DuplicateProgress) -> Void) {
            state = Mutex(DuplicateProgress(done: 0, total: total))
            sink = report
        }

        func add(_ bytes: UInt64) {
            sink(state.withLock { $0.done += bytes; return $0 })
        }

        func setTotal(_ total: UInt64) {
            sink(state.withLock { $0.total = max(total, $0.done); return $0 })
        }

        func report() { sink(state.withLock { $0 }) }
    }
}
