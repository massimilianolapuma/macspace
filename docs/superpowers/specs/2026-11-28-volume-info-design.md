# Volume info — Design (plan 4, part 3)

## Intent

Main spec §5.3: "Show at volume level: capacity, used, available, and (as info) purgeable space and local snapshots, explaining why totals can differ from Finder/System Settings." It also says: "The user can also pick another mounted volume or any folder."

Today the path row reads "Disco: 716,9 GB occupati", with a generic tooltip ("il resto è spazio del sistema, istantanee APFS o cartelle non leggibili"). The owner wants the difference explained item by item.

## Goals

- **The popover.** Clicking the disk figure in the path row opens it. It shows:
  - the volume's capacity, used space and free space;
  - the APFS container split by volume, with friendly names: Dati, Sistema, Avvio (Preboot), Ripristino (Recovery), Memoria virtuale (VM), and others by name;
  - how much of the Data volume MacSpace counted (the scan's root size), so what MacSpace did not see is plain;
  - purgeable space, as an estimate ("~");
  - the local snapshots on the scanned volume: how many and their names. Their size is not available without privileges, and the popover says so.
- **The target menu** also lists mounted volumes the user can browse: external disks and the like. Each one is a target like a chosen folder.

## Non-goals

- Deleting snapshots or purgeable space. This is an anti-goal of the main spec: shown as information only.
- Snapshot sizes. They need tools that are not public, or root.
- Containers other than the scanned volume's, for example simulator volumes.

## Owner's decisions

- **Where:** a popover on the disk figure (option A), not a sidebar tab.
- **The data source:** `diskutil apfs list -plist` and `diskutil apfs listSnapshots -plist <volume>` (approach 1). It is structured output, needs no root, and takes about 0.15 s, run off the main actor when the popover opens.
  - Approach 2, `getattrlist` per mounted volume, was rejected: it misses the unmounted System and Recovery volumes, so the sum would not match the used space.
  - Approach 3, IOKit registry properties, was rejected: they are undocumented.
- **Fallback:** if `diskutil` fails, or the volume is not APFS (exFAT, NFS), the popover shows only what `URLResourceValues` always gives: capacity, used, free and purgeable.

## My calls (owner did not object)

- **Purgeable** is computed as `volumeAvailableCapacityForImportantUsage - volumeAvailableCapacity`, clamped at 0, and shown as "~X".
- **Free space** is the Finder's figure, available for important usage, so it matches Finder.
- **Volume roles:**
  - `Data` is Dati, `System` is Sistema, `Preboot` is Avvio, `Recovery` is Ripristino, `VM` is Memoria virtuale;
  - any other role, or none, goes under its own name;
  - volumes under 100 MB are folded into "Altro".
- **Which container:** the one holding the scanned volume, matched by the BSD device name from `statfs(path).f_mntfromname`. For the startup disk the path is `/System/Volumes/Data`; `/` is the sealed system snapshot.
- **The volume list** comes from `FileManager.mountedVolumeURLs(… options: [.skipHiddenVolumes])`, minus the root and anything under `/System/Volumes`. A volume target reuses `ScanTarget.folder(url)`: boundary, snapshots (#33) and history work unchanged.
- **When the popover is available:** at the root of a finished scan whose root is a volume root (the startup disk, or a listed volume).

## Design

### Core: `VolumeInfo`

New file `MacSpaceCore/Sources/MacSpaceCore/Volume/VolumeInfo.swift`.

```swift
public struct VolumeInfo: Sendable, Equatable {
    public struct Part: Sendable, Equatable { public var name: String; public var role: Role; public var bytes: UInt64 }
    public enum Role: String, Sendable { case data, system, preboot, recovery, vm, other }
    public var capacity: UInt64          // container ceiling, or the volume's total without diskutil
    public var free: UInt64              // available for important usage (Finder's figure)
    public var purgeable: UInt64         // estimate
    public var parts: [Part]             // container volumes, largest first; empty without diskutil
    public var snapshots: [String]?      // names on the scanned volume; nil when unknown
    public var used: UInt64 { capacity - free }   // saturating
}
```

- `static func parse(containers: Data, snapshots: Data?, device: String, capacity: UInt64, free: UInt64, available: UInt64) -> VolumeInfo` is pure and is the function the tests cover.
- `static func read(volumeAt path: String) -> VolumeInfo?` reads `URLResourceValues` and `statfs`, runs `/usr/sbin/diskutil` through `Process` with a 5 s timeout, and calls `parse`. It returns nil only when not even the resource values can be read.

### App

- **The path row's disk fact** becomes a button: plain text styling, with the same look as now plus a hover affordance. It opens `VolumePopover`.
- **`VolumePopover`** loads `VolumeInfo.read` off the main actor when it opens, with a spinner meanwhile. It shows:
  - the title "<volume name> · <capacity>";
  - a stacked bar of the parts and free space, using the chart palette's neutral tones; Dati is emphasised;
  - one row per part with its figure. Under Dati: "di cui contati da MacSpace: <root size>". When some folders were unreadable: "<N> cartelle non leggibili".
  - "Eliminabile (gestito da macOS): ~<X>";
  - "Istantanee locali: nessuna", or "<N>" followed by their names, then "dimensione non disponibile";
  - a closing line explaining the Finder figure: "Il Finder mostra come disponibile anche lo spazio eliminabile."
- **The target menu** gains a section listing the mounted volumes, between the startup disk and the chosen folder.
- **Copy** is Italian and goes in `Localizable.xcstrings`, edited by hand.

## Amendments (live check and final review)

- **"Libero" is the container's free space** (`CapacityFree`). With the parts it makes up the capacity. Finder's available figure counts the purgeable space too, and showing it as "Libero" made the bar overflow (owner's live check).
- **The closing line ties the popover to the clicked figure:** "Il Finder mostra <X> occupati e <Y> disponibili: lo spazio eliminabile conta come disponibile." Here `finderUsed` is the volume's total less Finder's available (final review I3).
- **"Contati da MacSpace" is a line of its own, not "di cui" under Dati,** because a startup-disk scan also counts the system volume's files.
- **Unknown snapshots read "Istantanee locali: non disponibili".**
- **`diskutil`'s two calls share one 5 s deadline** (final review I2). Output is never read before its reader has finished (I1).
- **The popover also opens from the sunburst's center at the root,** by pointer or by an accessibility action (I4).

## Tests (Core)

**`parse`, with the owner's real `diskutil apfs list -plist` saved as a test fixture:**
- the parts and their figures (Data 683.2 GB, and so on);
- the sum of the parts plus free space equals the container ceiling, within rounding;
- roles map to the right names;
- small volumes fold into "Altro".

**Fallbacks:**
- missing or malformed plist data, or a device in no container: parts empty, figures from the resource values;
- snapshots: an empty list, two names, and malformed data (nil).

**Purgeable:**
- a negative difference clamps to 0.

The app is verified live with the owner, and must pass the rigorous visual check:
- the popover's look, light and dark;
- the volume list with a USB stick, if one is at hand.

## Left to the builder

- The exact popover layout and spacing, within the existing Fusion style (`FusionPalette`, `WindowLayout`).
- Whether the bar's free segment is hatched or plain.
