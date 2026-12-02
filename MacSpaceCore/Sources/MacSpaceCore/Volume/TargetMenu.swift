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

    /// Whether a folder chosen at `path` is the startup disk ("/"): it is then the startup disk's
    /// entry, not a folder named like it.
    public static func isStartupDisk(_ path: String) -> Bool { normalized(path) == "/" }

    // MARK: Eject and rename

    /// What a volume's eject or rename does to one of the paths the window holds.
    public enum Step: Sendable, Equatable {
        case keep
        /// It was on the ejected volume.
        case drop
        /// It was on the renamed volume: from its old path (normalized) to its new one.
        case move(from: String, to: String)
    }

    /// What a volume's eject or rename changes: the volumes listed (at once, before they are read
    /// again), the chosen folder, the target, and the tree shown.
    public struct Change: Sendable, Equatable {
        public var volumes: [MountedVolume]
        public var chosen: Step
        public var target: Step
        public var shown: Step

        public init(volumes: [MountedVolume], chosen: Step, target: Step, shown: Step) {
            self.volumes = volumes
            self.chosen = chosen
            self.target = target
            self.shown = shown
        }
    }

    /// `NSWorkspace`'s userInfo keys (`volumeURLUserInfoKey`, `oldVolumeURLUserInfoKey`,
    /// `localizedVolumeNameUserInfoKey`); the tests build their dictionaries with AppKit's own.
    static let volumeURLKey = "NSWorkspaceVolumeURLKey"
    static let oldVolumeURLKey = "NSWorkspaceVolumeOldURLKey"
    static let volumeNameKey = "NSWorkspaceVolumeLocalizedNameKey"

    /// After `didUnmountNotification` (its `userInfo`): what was on the ejected volume is dropped.
    /// `chosen`, `target` and `shown` are paths (the target's nil for the startup disk; the
    /// shown tree's root nil when none). Without the volume's URL nothing changes.
    public static func afterUnmount(_ userInfo: [AnyHashable: Any], chosen: String?, target: String?, shown: String?,
                                    volumes: [MountedVolume]) -> Change {
        guard let volume = path(userInfo, volumeURLKey) else {
            return Change(volumes: volumes, chosen: .keep, target: .keep, shown: .keep)
        }
        func step(_ path: String?) -> Step {
            guard let path, isOn(path, volume: volume) else { return .keep }
            return .drop
        }
        return Change(volumes: volumes.filter { $0.path != volume }, chosen: step(chosen), target: step(target),
                      shown: step(shown))
    }

    /// After `didRenameVolumeNotification` (its `userInfo`): what was on the renamed volume moves
    /// to its new mount point, and its entry takes the new path and name. Paths as for
    /// `afterUnmount`. Without both URLs nothing changes.
    public static func afterRename(_ userInfo: [AnyHashable: Any], chosen: String?, target: String?, shown: String?,
                                   volumes: [MountedVolume]) -> Change {
        guard let new = path(userInfo, volumeURLKey), let old = path(userInfo, oldVolumeURLKey) else {
            return Change(volumes: volumes, chosen: .keep, target: .keep, shown: .keep)
        }
        let name = userInfo[volumeNameKey] as? String ?? (new as NSString).lastPathComponent
        func step(_ path: String?) -> Step {
            guard let path, let moved = renamed(path, from: old, to: new) else { return .keep }
            return .move(from: normalized(path), to: moved)
        }
        return Change(volumes: volumes.map { $0.path == old ? MountedVolume(path: new, name: name) : $0 },
                      chosen: step(chosen), target: step(target), shown: step(shown))
    }

    /// The normalized path of the URL under `key` in `userInfo`.
    private static func path(_ userInfo: [AnyHashable: Any], _ key: String) -> String? {
        (userInfo[key] as? URL).map { normalized($0.path(percentEncoded: false)) }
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
