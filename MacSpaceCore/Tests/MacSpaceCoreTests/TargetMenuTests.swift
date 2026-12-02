import AppKit
import Testing
@testable import MacSpaceCore

/// The target menu's volumes (#82): which ones it offers, the toolbar's icon, and what an eject or
/// a rename does to the chosen folder.

private let usb = MountedVolume(path: "/Volumes/USB", name: "USB")
private let usb2 = MountedVolume(path: "/Volumes/USB 2", name: "USB 2")
private let share = MountedVolume(path: "/Volumes/Share", name: "Share")

/// The startup disk and its system volumes are not offered: the startup disk has its own entry.
@Test func onlyOtherVolumesAreSelectable() {
    let mounted = [MountedVolume(path: "/", name: "Macintosh HD"),
                   MountedVolume(path: "/System/Volumes/Data", name: "Data"),
                   MountedVolume(path: "/System/Volumes/Preboot", name: "Preboot"),
                   usb, share]
    #expect(MountedVolume.selectable(mounted) == [usb, share])
}

/// Mount points end in "/" when read as directory URLs: the slash is dropped, so they compare.
@Test func mountPointsAreNormalized() {
    #expect(MountedVolume(path: "/Volumes/USB/", name: "USB").path == "/Volumes/USB")
    #expect(MountedVolume(path: "/", name: "Macintosh HD").path == "/")
    #expect(TargetMenu.normalized("/Volumes/USB//") == "/Volumes/USB")
    #expect(TargetMenu.normalized("/") == "/")
}

/// A volume that is the chosen folder shows once: as the chosen folder, not again under "Volumi".
@Test func theChosenVolumeIsListedOnce() {
    #expect(TargetMenu.volumes([usb, share], chosen: nil) == [usb, share])
    #expect(TargetMenu.volumes([usb, share], chosen: "/Volumes/USB") == [share])
    #expect(TargetMenu.volumes([usb, share], chosen: "/Volumes/USB/") == [share])
    // A folder on a volume is not the volume: the volume stays offered.
    #expect(TargetMenu.volumes([usb, share], chosen: "/Volumes/USB/Foto") == [usb, share])
    #expect(TargetMenu.volumes([usb, usb2], chosen: "/Volumes/USB 2") == [usb])
}

/// The toolbar's icon: the startup disk's, a volume's for a volume's root, else a folder's.
@Test func theIconFollowsTheTarget() {
    #expect(TargetMenu.icon(chosen: nil, volumes: [usb]) == .startupDisk)
    #expect(TargetMenu.icon(chosen: "/", volumes: [usb]) == .startupDisk)
    #expect(TargetMenu.icon(chosen: "/Volumes/USB", volumes: [usb]) == .volume)
    #expect(TargetMenu.icon(chosen: "/Volumes/USB/", volumes: [usb]) == .volume)
    #expect(TargetMenu.icon(chosen: "/Volumes/USB/Foto", volumes: [usb]) == .folder)
    #expect(TargetMenu.icon(chosen: "/Users/me/Documents", volumes: [usb]) == .folder)
    // Ejected meanwhile: no longer a volume.
    #expect(TargetMenu.icon(chosen: "/Volumes/USB", volumes: []) == .folder)
}

/// An ejected volume takes the folders on it along: its root and anything below, not a sibling
/// whose name starts the same.
@Test func ejectingAVolumeTakesItsFolders() {
    #expect(TargetMenu.isOn("/Volumes/USB", volume: "/Volumes/USB"))
    #expect(TargetMenu.isOn("/Volumes/USB/", volume: "/Volumes/USB/"))
    #expect(TargetMenu.isOn("/Volumes/USB/Foto/2026", volume: "/Volumes/USB"))
    #expect(!TargetMenu.isOn("/Volumes/USB 2", volume: "/Volumes/USB"))
    #expect(!TargetMenu.isOn("/Volumes/USBkey/Foto", volume: "/Volumes/USB"))
    #expect(!TargetMenu.isOn("/Users/me", volume: "/Volumes/USB"))
    // The startup disk is never ejected; "/" holds no chosen folder apart.
    #expect(!TargetMenu.isOn("/Users/me", volume: "/"))
}

/// A renamed volume moves its mount point: a folder on it moves along, keeping its place below.
@Test func renamingAVolumeMovesItsFolders() {
    #expect(TargetMenu.renamed("/Volumes/USB", from: "/Volumes/USB", to: "/Volumes/Foto")
            == "/Volumes/Foto")
    #expect(TargetMenu.renamed("/Volumes/USB/2026/Estate", from: "/Volumes/USB/", to: "/Volumes/Foto/")
            == "/Volumes/Foto/2026/Estate")
    #expect(TargetMenu.renamed("/Volumes/USB 2/x", from: "/Volumes/USB", to: "/Volumes/Foto") == nil)
    #expect(TargetMenu.renamed("/Users/me", from: "/Volumes/USB", to: "/Volumes/Foto") == nil)
}

// MARK: - Eject and rename, from the notifications' own userInfo (AppKit's keys)

private func info(_ url: String, old: String? = nil, name: String? = nil) -> [AnyHashable: Any] {
    var info: [AnyHashable: Any] = [NSWorkspace.volumeURLUserInfoKey: URL(filePath: url, directoryHint: .isDirectory)]
    if let old { info[NSWorkspace.oldVolumeURLUserInfoKey] = URL(filePath: old, directoryHint: .isDirectory) }
    if let name { info[NSWorkspace.localizedVolumeNameUserInfoKey] = name }
    return info
}

/// Ejecting the target volume drops the chosen folder, falls back to the startup disk, clears the
/// tree shown of it, and drops the volume from the menu at once.
@Test func unmountOfTheTargetVolume() {
    let change = TargetMenu.afterUnmount(info("/Volumes/USB"), chosen: "/Volumes/USB/", target: "/Volumes/USB/",
                                         shown: "/Volumes/USB", volumes: [usb, share])
    #expect(change == TargetMenu.Change(volumes: [share], chosen: .drop, target: .drop, shown: .drop))
}

/// A folder on the ejected volume, chosen but not the target (the startup disk is): only the
/// chosen folder goes; the startup disk's tree stays.
@Test func unmountOfAChosenFolderThatIsNotTheTarget() {
    let change = TargetMenu.afterUnmount(info("/Volumes/USB"), chosen: "/Volumes/USB/Foto", target: nil,
                                         shown: "/", volumes: [usb, share])
    #expect(change == TargetMenu.Change(volumes: [share], chosen: .drop, target: .keep, shown: .keep))
}

/// Another volume ejected: only the menu changes. Without the volume's URL: nothing changes.
@Test func unmountOfAnotherVolume() {
    let change = TargetMenu.afterUnmount(info("/Volumes/Share"), chosen: "/Volumes/USB", target: "/Volumes/USB",
                                         shown: "/Volumes/USB", volumes: [usb, share])
    #expect(change == TargetMenu.Change(volumes: [usb], chosen: .keep, target: .keep, shown: .keep))
    // The old URL's key is not the ejected volume's.
    let wrongKey: [AnyHashable: Any] = [NSWorkspace.oldVolumeURLUserInfoKey: URL(filePath: "/Volumes/USB")]
    #expect(TargetMenu.afterUnmount(wrongKey, chosen: "/Volumes/USB", target: "/Volumes/USB",
                                    shown: "/Volumes/USB", volumes: [usb])
            == TargetMenu.Change(volumes: [usb], chosen: .keep, target: .keep, shown: .keep))
}

/// Renaming the target volume moves the chosen folder, the target and the shown tree along, and
/// the menu's entry takes the new path and name at once.
@Test func renameOfTheTargetVolume() {
    let change = TargetMenu.afterRename(info("/Volumes/Foto", old: "/Volumes/USB", name: "Foto"),
                                        chosen: "/Volumes/USB/2026", target: "/Volumes/USB/2026",
                                        shown: "/Volumes/USB/2026", volumes: [usb, share])
    let move = TargetMenu.Step.move(from: "/Volumes/USB/2026", to: "/Volumes/Foto/2026")
    #expect(change == TargetMenu.Change(volumes: [MountedVolume(path: "/Volumes/Foto", name: "Foto"), share],
                                        chosen: move, target: move, shown: move))
}

/// The chosen folder is on the renamed volume but the target is the startup disk: the target
/// stays, and so does the startup disk's tree.
@Test func renameOfAChosenVolumeThatIsNotTheTarget() {
    let change = TargetMenu.afterRename(info("/Volumes/Foto", old: "/Volumes/USB", name: "Foto"),
                                        chosen: "/Volumes/USB", target: nil, shown: "/", volumes: [usb])
    #expect(change == TargetMenu.Change(volumes: [MountedVolume(path: "/Volumes/Foto", name: "Foto")],
                                        chosen: .move(from: "/Volumes/USB", to: "/Volumes/Foto"),
                                        target: .keep, shown: .keep))
}

/// Without the old URL nothing can be moved; without a name, the new mount point's last component.
/// Swapped keys (the new URL read as the old one) move nothing either.
@Test func renameNeedsBothURLs() {
    let none = TargetMenu.afterRename(info("/Volumes/Foto"), chosen: "/Volumes/USB", target: "/Volumes/USB",
                                      shown: "/Volumes/USB", volumes: [usb])
    #expect(none == TargetMenu.Change(volumes: [usb], chosen: .keep, target: .keep, shown: .keep))
    let unnamed = TargetMenu.afterRename(info("/Volumes/Foto", old: "/Volumes/USB"), chosen: nil, target: nil,
                                         shown: nil, volumes: [usb, share])
    #expect(unnamed.volumes == [MountedVolume(path: "/Volumes/Foto", name: "Foto"), share])
    let swapped = TargetMenu.afterRename(info("/Volumes/USB", old: "/Volumes/Foto"), chosen: "/Volumes/USB",
                                         target: "/Volumes/USB", shown: "/Volumes/USB", volumes: [usb])
    #expect(swapped.chosen == .keep && swapped.target == .keep && swapped.shown == .keep)
}

/// "/" picked with "Scegli cartella…" is the startup disk, not a folder named like it.
@Test func choosingTheRootIsTheStartupDisk() {
    #expect(TargetMenu.isStartupDisk("/"))
    #expect(TargetMenu.isStartupDisk("//"))
    #expect(!TargetMenu.isStartupDisk("/Users"))
    #expect(!TargetMenu.isStartupDisk("/System/Volumes/Data/Users"))
}

/// Live, on this Mac: the volumes read never include the startup disk or its system volumes.
@Test func readsTheMountedVolumes() {
    let volumes = MountedVolume.read()
    #expect(!volumes.contains { $0.path == "/" || $0.path.hasPrefix("/System/Volumes/") })
    #expect(volumes.allSatisfy { !$0.name.isEmpty && !$0.path.hasSuffix("/") })
}
