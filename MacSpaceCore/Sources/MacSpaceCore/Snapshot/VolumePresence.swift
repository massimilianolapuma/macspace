import Darwin

/// Tells a folder that is gone from one whose volume is not connected (#108). Only volumes below
/// `/Volumes`, where macOS mounts disks and shares, are known: a folder on a volume mounted
/// anywhere else counts as one of the disk that holds the mount point.
public enum VolumePresence {
    /// Whether `path` is below `/Volumes` with no volume there now. True too when the path exists,
    /// in an ordinary folder left in the volume's place.
    public static func isAbsent(_ path: String) -> Bool {
        isAbsent(path, volumes: "/Volumes", look: entry)
    }

    /// What `isAbsent` needs to know of the object at a path.
    struct Entry {
        var device: Int32
        var isLink = false
    }

    /// `isAbsent(_:)` for volumes mounted below `volumes`, with `look` describing the object at a
    /// path (nil: none, or it cannot be looked at). The deepest part of `path` that is there tells:
    /// on the device of `volumes` itself, it is an ordinary folder and no volume is mounted along
    /// the path, however deep. A link on the way to a volume (the startup disk's entry is one) counts
    /// as a volume.
    static func isAbsent(_ path: String, volumes: String, look: (String) -> Entry?) -> Bool {
        guard path.hasPrefix(volumes + "/"), let parent = look(volumes) else { return false }
        var ancestor = volumes
        var deepest = parent
        for name in path.dropFirst(volumes.count).split(separator: "/") {
            ancestor += "/" + name
            guard let entry = look(ancestor) else { break }
            if entry.isLink, deepest.device == parent.device { return false }
            deepest = entry
        }
        return ancestor != volumes && deepest.device == parent.device
    }

    /// The object at `path` itself (a link is not followed).
    static func entry(_ path: String) -> Entry? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Entry(device: info.st_dev, isLink: info.st_mode & S_IFMT == S_IFLNK)
    }
}
