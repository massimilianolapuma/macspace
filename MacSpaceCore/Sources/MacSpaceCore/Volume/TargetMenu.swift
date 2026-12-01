import Foundation

/// A mounted volume the target menu can offer (#37): its mount point and its name as Finder shows it.
public struct MountedVolume: Sendable, Hashable {
    /// The mount point, without a trailing "/" (`TargetMenu.normalized`).
    public let path: String
    public let name: String

    public init(path: String, name: String) {
        self.path = TargetMenu.normalized(path)
        self.name = name
    }

    /// All but the startup disk and its system volumes: the startup disk has an entry of its own.
    static func selectable(_ volumes: [MountedVolume]) -> [MountedVolume] {
        volumes.filter { $0.path != "/" && !$0.path.hasPrefix("/System/Volumes/") }
    }

    /// The mounted volumes the target menu offers, read now (#82). Blocking (a slow network share
    /// can hold it up): call it off the main actor.
    public static func read() -> [MountedVolume] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeLocalizedNameKey],
                                                         options: [.skipHiddenVolumes]) ?? []
        return selectable(urls.map { url in
            let name = (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName
            return MountedVolume(path: url.path(percentEncoded: false), name: name ?? url.lastPathComponent)
        })
    }
}

/// What the target menu shows of the mounted volumes (#82): each volume once, the toolbar's icon,
/// and what an eject or a rename does to the chosen folder. Paths compare without a trailing "/".
public enum TargetMenu {
    /// The toolbar's icon for the target.
    public enum Icon: Sendable { case startupDisk, volume, folder }

    /// `path` without trailing "/" ("/" itself stays).
    static func normalized(_ path: String) -> String {
        var path = Substring(path)
        while path.count > 1, path.hasSuffix("/") { path = path.dropLast() }
        return String(path)
    }

    /// The volumes listed under "Volumi": all but the chosen folder (a path; nil: none), which the
    /// menu already shows as the chosen folder.
    public static func volumes(_ volumes: [MountedVolume], chosen: String?) -> [MountedVolume] {
        guard let chosen else { return volumes }
        let path = normalized(chosen)
        return volumes.filter { $0.path != path }
    }

    /// The icon for the chosen folder (nil: the startup disk): a volume's for a volume's root, the
    /// startup disk's for "/", else a folder's.
    public static func icon(chosen: String?, volumes: [MountedVolume]) -> Icon {
        guard let chosen else { return .startupDisk }
        let path = normalized(chosen)
        if path == "/" { return .startupDisk }
        return volumes.contains { $0.path == path } ? .volume : .folder
    }

    /// Whether `path` is on the volume mounted at `volume`: its root or anything below it. Never
    /// for the startup disk ("/"), which is not ejected.
    public static func isOn(_ path: String, volume: String) -> Bool {
        relative(normalized(path), to: normalized(volume)) != nil
    }

    /// `path` moved along with its volume, renamed from mount point `old` to `new`; nil when
    /// `path` is not on that volume.
    public static func renamed(_ path: String, from old: String, to new: String) -> String? {
        guard let rest = relative(normalized(path), to: normalized(old)) else { return nil }
        return normalized(new) + rest
    }

    /// What follows `root` in `path` ("" for the root itself, else "/…"); nil when `path` is not
    /// at or below `root`, or `root` is "/".
    private static func relative(_ path: String, to root: String) -> String? {
        guard root != "/" else { return nil }
        if path == root { return "" }
        guard path.hasPrefix(root + "/") else { return nil }
        return String(path.dropFirst(root.count))
    }
}
