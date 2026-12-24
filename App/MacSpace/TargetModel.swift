import Foundation
import MacSpaceCore
import Observation

/// Where the last target is remembered across launches, by key: the app's defaults, or a store of
/// a test's own, so no test writes the owner's (#82).
protocol TargetMemory {
    func string(forKey key: String) -> String?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: TargetMemory {}

/// A window's scan target (#82): the target itself, the folder chosen beside the startup disk, the
/// mounted volumes the menu offers, what a volume's mount, eject and rename do to them and to the
/// scan on screen, and the last target, remembered across launches. `ContentView` shows it and
/// forwards the picks and the volume notifications; the tests drive it with a volume list and a
/// store of their own.
@MainActor @Observable
final class TargetModel {
    /// What to scan; the last one used, across launches (`lastTargetKey`).
    private(set) var target: ScanTarget
    /// The folder picked with "Scegli cartella…" and its display name, resolved once.
    private(set) var chosenFolder: (url: URL, name: String)?
    /// Mounted volumes the user can browse (external disks and the like), read off the main actor
    /// (a slow network share would stall it) by `readVolumes`: at launch, and as volumes come, go
    /// and are renamed.
    private(set) var volumes: [MountedVolume] = []

    /// The next target change is the app's own (a volume ejected or renamed): it starts no scan.
    @ObservationIgnored private var switchingQuietly = false
    /// The read of the mounted volumes under way, if any.
    @ObservationIgnored private var volumesRead: Task<Void, Never>?
    /// The window's scan: a target's snapshot opens in it, an ejected volume's tree leaves it.
    @ObservationIgnored private let scan: ScanModel
    @ObservationIgnored private let volumeReader: @Sendable () -> [MountedVolume]
    @ObservationIgnored private let memory: any TargetMemory
    /// Whether a path is on a volume not connected (`VolumePresence.isAbsent`, or a test's).
    @ObservationIgnored private let isAbsent: (String) -> Bool

    /// Where the last target is remembered: "startupDisk", or a folder's path.
    static let lastTargetKey = "lastScanTarget"

    /// The target of `scan`'s window, starting from the remembered one. `readVolumes` reads the
    /// mounted volumes (blocking: it is called off the main actor) and `memory` remembers the last
    /// target: the real ones unless a test gives its own. Snapshots are those of `scan`.
    init(scan: ScanModel, readVolumes: @escaping @Sendable () -> [MountedVolume] = { MountedVolume.read() },
         memory: any TargetMemory = UserDefaults.standard,
         isAbsent: @escaping (String) -> Bool = VolumePresence.isAbsent) {
        self.scan = scan
        volumeReader = readVolumes
        self.memory = memory
        self.isAbsent = isAbsent
        let remembered = Self.rememberedFolder(in: memory, isAbsent: isAbsent)
        chosenFolder = remembered
        target = remembered.map { .folder($0.url) } ?? .startupDisk
    }

    // MARK: What the menu shows

    /// The volumes listed under "Volumi": the chosen volume shows once, above, as the chosen folder.
    var listedVolumes: [MountedVolume] {
        TargetMenu.volumes(volumes, chosen: chosenFolder?.url.path(percentEncoded: false))
    }

    /// The toolbar's icon: the startup disk's, a volume's for a volume's root, else a folder's.
    var icon: TargetMenu.Icon {
        let chosen: String? = if case let .folder(url) = target { url.path(percentEncoded: false) } else { nil }
        return TargetMenu.icon(chosen: chosen, volumes: volumes)
    }

    /// The target's name after resolving links, as the chart root shows it.
    var targetName: String {
        switch target {
        case .startupDisk: ScanModel.startupDiskName
        case .folder: chosenFolder?.name ?? ""
        }
    }

    // MARK: Picking a target

    /// The menu's pick between the startup disk and the chosen folder. `rebuildApps` as for
    /// `setTarget`.
    func select(_ target: ScanTarget, replacingScan rebuildApps: @MainActor () -> Void) {
        setTarget(target, replacingScan: rebuildApps)
    }

    /// A volume picked under "Volumi": it is the chosen folder, and the target. `rebuildApps` as
    /// for `setTarget`.
    func choose(_ volume: MountedVolume, replacingScan rebuildApps: @MainActor () -> Void) {
        let url = URL(filePath: volume.path, directoryHint: .isDirectory)
        chosenFolder = (url, volume.name)
        setTarget(.folder(url), replacingScan: rebuildApps)
    }

    /// A folder picked with "Scegli cartella…": it is the chosen folder, and the target.
    /// `rebuildApps` as for `setTarget`.
    func choose(_ url: URL, replacingScan rebuildApps: @MainActor () -> Void) {
        // "/" is the startup disk, which has its own entry.
        if TargetMenu.isStartupDisk(url.path(percentEncoded: false)) {
            setTarget(.startupDisk, replacingScan: rebuildApps)
            return
        }
        // Resolved here, once: the toolbar reads the name on every progress update.
        chosenFolder = (url, ScanModel.root(of: .folder(url)).name)
        setTarget(.folder(url), replacingScan: rebuildApps)
    }

    /// Makes `new` the target, when it is another one, and remembers it. Its snapshot shows at once
    /// and refreshes; without one, picking another target mid-scan replaces the running scan
    /// (`rebuildApps` is called first: the installed apps are indexed again, as for "Analizza"),
    /// else nothing starts. A switch the app made itself (a volume ejected or renamed) starts
    /// nothing.
    private func setTarget(_ new: ScanTarget, replacingScan rebuildApps: @MainActor () -> Void = {}) {
        guard new != target else { return }
        target = new
        remember(new)
        let running = !switchingQuietly && (scan.isScanning || scan.update != nil)
        switchingQuietly = false
        if running { rebuildApps() }
        scan.open(new, scanIfMissing: running)
    }

    // MARK: Volumes coming, going and renamed

    /// Reads the mounted volumes again, off the main actor; a read still under way is dropped for
    /// this one.
    func readVolumes() {
        volumesRead?.cancel()
        let read = volumeReader
        volumesRead = Task {
            let volumes = await Task.detached(priority: .userInitiated) { read() }.value
            guard !Task.isCancelled else { return }
            self.volumes = volumes
        }
    }

    /// A volume was mounted (`NSWorkspace.didMountNotification`): the list is read again.
    func volumeMounted() {
        readVolumes()
    }

    /// A volume was ejected (`NSWorkspace.didUnmountNotification`, its `userInfo`): it leaves the
    /// menu at once. A tree shown of it goes (its work stops first, so no scan starts), the chosen
    /// folder on it goes, and a target on it falls back to the startup disk, as at launch when the
    /// remembered folder is missing. Its snapshot stays, for when the volume comes back.
    func volumeUnmounted(_ userInfo: [AnyHashable: Any]) {
        let held = heldPaths
        let change = TargetMenu.afterUnmount(userInfo, chosen: held.chosen, target: held.target, shown: held.shown,
                                             volumes: volumes)
        volumes = change.volumes
        if change.shown == .drop { scan.clear() }
        if change.chosen == .drop { chosenFolder = nil }
        if change.target == .drop {
            switchingQuietly = true
            setTarget(.startupDisk)
        }
        readVolumes()
    }

    /// A volume was renamed (`NSWorkspace.didRenameVolumeNotification`, its `userInfo`): its entry
    /// takes the new path and name at once, and the chosen folder on it moves along with its
    /// snapshot (re-keyed off the main actor), then the target, so the snapshot shows under the new
    /// paths and refreshes. A tree shown of it whose snapshot cannot follow goes: its paths are dead.
    func volumeRenamed(_ userInfo: [AnyHashable: Any]) {
        moveWithRenamedVolume(userInfo)
        readVolumes()
    }

    private func moveWithRenamedVolume(_ userInfo: [AnyHashable: Any]) {
        let held = heldPaths
        let change = TargetMenu.afterRename(userInfo, chosen: held.chosen, target: held.target, shown: held.shown,
                                            volumes: volumes)
        volumes = change.volumes
        let movesShown = change.shown != .keep
        guard case let .move(from, to) = change.chosen, let chosen = chosenFolder else {
            if movesShown { scan.clear() }
            return
        }
        let movesTarget = change.target != .keep
        // Its work reads dead paths.
        if movesShown { scan.cancel() }
        let url = URL(filePath: to, directoryHint: .isDirectory)
        let (rootPath, rootName) = ScanModel.root(of: .folder(url))
        let snapshots = scan.dependencies.snapshots
        Task {
            let moved = await Task.detached(priority: .userInitiated) {
                snapshots.moveFolder(from: from, to: rootPath, rootName: rootName)
            }.value
            // Another folder was chosen meanwhile.
            guard chosenFolder?.url == chosen.url else { return }
            if movesShown, !moved || !movesTarget { scan.clear() }
            chosenFolder = (url, rootName)
            if movesTarget {
                switchingQuietly = true
                setTarget(.folder(url))
            }
        }
    }

    /// The chosen folder's path, the target's (nil: the startup disk) and the shown tree's root
    /// (nil: none), as `TargetMenu.afterUnmount` / `afterRename` take them.
    private var heldPaths: (chosen: String?, target: String?, shown: String?) {
        let target: String? = if case let .folder(url) = target { url.path(percentEncoded: false) } else { nil }
        return (chosenFolder?.url.path(percentEncoded: false), target, scan.hasScan ? scan.shownRootPath : nil)
    }

    // MARK: The last target

    /// At launch: the last target reopens from its snapshot, refreshed out of sight; without one,
    /// the window waits for "Analizza" as on a first launch.
    func openLastTarget() {
        forgetMissingFolder()
        scan.open(target, scanIfMissing: false)
    }

    /// The remembered folder, when the last target was one that still exists. A folder left in the
    /// place of a volume not connected is not it (#108).
    private static func rememberedFolder(in memory: any TargetMemory,
                                         isAbsent: (String) -> Bool) -> (url: URL, name: String)? {
        guard let path = memory.string(forKey: lastTargetKey), path != "startupDisk",
              !TargetMenu.isStartupDisk(path), !isAbsent(path),
              FileManager.default.fileExists(atPath: path) else { return nil }
        let url = URL(filePath: path, directoryHint: .isDirectory)
        return (url, ScanModel.root(of: .folder(url)).name)
    }

    private func remember(_ target: ScanTarget) {
        let value = switch target {
        case .startupDisk: "startupDisk"
        case .folder: ScanModel.root(of: target).path
        }
        memory.set(value, forKey: Self.lastTargetKey)
    }

    /// The folder snapshot goes when the folder it was taken of is gone (whichever folder it is,
    /// never another still there, #81, nor one on a volume not connected, #108); the remembered
    /// folder gone or its volume not connected, the startup disk is remembered.
    private func forgetMissingFolder() {
        scan.dependencies.snapshots.forgetGoneFolder()
        guard let path = memory.string(forKey: Self.lastTargetKey), path != "startupDisk",
              isAbsent(path) || !FileManager.default.fileExists(atPath: path) else { return }
        remember(.startupDisk)
    }
}
