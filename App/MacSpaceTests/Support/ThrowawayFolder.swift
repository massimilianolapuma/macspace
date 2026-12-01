import Foundation

/// A folder of the test's own to scan and trash from, `~/Library/Caches/MacSpaceTests-<UUID>`: in
/// the home, because the real safety rules protect the system's temporary folder (`/private/…`),
/// so nothing there could be moved to a Trash. It is removed when the last reference goes, also
/// when the test throws: keep it referenced until the test ends, the fixtures go with it.
final class ThrowawayFolder {
    /// The folder the test scans: `…/MacSpaceTests-<UUID>/scan`.
    let scanRoot: URL
    /// Where a `FakeTrash` moves items: `…/MacSpaceTests-<UUID>/trash`, beside `scanRoot`, so a
    /// scan never lists what was moved.
    let trash: URL
    private let base: URL

    init() throws {
        base = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
            .appending(path: "Library/Caches/MacSpaceTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        scanRoot = base.appending(path: "scan", directoryHint: .isDirectory)
        trash = base.appending(path: "trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scanRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: base)
    }

    /// Creates a file of exactly `bytes` bytes at `rel` below `scanRoot`, with the folders above it.
    @discardableResult
    func file(_ rel: String, bytes: Int) throws -> URL {
        let url = scanRoot.appending(path: rel, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xA5, count: bytes).write(to: url, options: .withoutOverwriting)
        return url
    }

    /// Deletes the file or folder at `rel` below `scanRoot`.
    func remove(_ rel: String) throws {
        try FileManager.default.removeItem(at: scanRoot.appending(path: rel))
    }
}
