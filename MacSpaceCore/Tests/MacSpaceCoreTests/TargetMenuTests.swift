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

/// Live, on this Mac: the volumes read never include the startup disk or its system volumes.
@Test func readsTheMountedVolumes() {
    let volumes = MountedVolume.read()
    #expect(!volumes.contains { $0.path == "/" || $0.path.hasPrefix("/System/Volumes/") })
    #expect(volumes.allSatisfy { !$0.name.isEmpty && !$0.path.hasSuffix("/") })
}
