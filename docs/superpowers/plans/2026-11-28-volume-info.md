# Volume Info Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A popover on the disk figure explains the volume's space item by item (container volumes, the part MacSpace counted, purgeable space, local snapshots), and the target menu lists mounted volumes.

**Architecture:**
- **Core.** `VolumeInfo` parses `diskutil apfs list -plist` and `diskutil apfs listSnapshots -plist` with a pure `parse`, which is tested against the owner's real plist. `read` runs `diskutil` and reads the resource values.
- **App.** A `VolumePopover` loads it off the main actor. `ContentView` makes the disk fact a button and lists the volumes in the target menu.

**Tech Stack:** Swift 6, Foundation `Process` and `PropertyListSerialization`, SwiftUI, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-11-28-volume-info-design.md` (issue #37)

## Global Constraints

- **`diskutil`** is `/usr/sbin/diskutil`, run with arguments `apfs list -plist` and `apfs listSnapshots -plist <path>`. It has a 5 s timeout, and never runs on the main actor.
- **Figures:**
  - purgeable is `max(0, availableForImportantUsage - available)`;
  - free is `availableForImportantUsage`;
  - capacity is the container's `CapacityCeiling` when one is found, else `volumeTotalCapacity`.
- **Roles:** `Data` is Dati, `System` is Sistema, `Preboot` is Avvio, `Recovery` is Ripristino, `VM` is Memoria virtuale. Any other role goes under the volume's own `Name`. Parts under 100 MB (100 000 000 bytes) fold into one "Altro" part.
- **Container match:** by the scanned volume's BSD name from `statfs(path).f_mntfromname`, with `/dev/` removed. For the startup disk the path is `/System/Volumes/Data`.
- **Volumes in the menu:** `FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeLocalizedNameKey], options: [.skipHiddenVolumes])`, without `/` and anything under `/System/Volumes/`.
- **Copy** (Italian, `Localizable.xcstrings`, edited by hand):
  - "Dati", "Sistema", "Avvio", "Ripristino", "Memoria virtuale", "Altro", "Libero";
  - "di cui contati da MacSpace: %@";
  - "Eliminabile (gestito da macOS): ~%@";
  - "Istantanee locali: nessuna";
  - "Istantanee locali: %lld";
  - "Dimensione delle istantanee non disponibile";
  - "Il Finder mostra come disponibile anche lo spazio eliminabile.";
  - "Dettagli del volume non disponibili";
  - "Volumi".
- **Commits** carry no attribution lines. Never commit `Local.xcconfig`. Leave `docs/macspace-audit.md` and `.impeccable/` alone.

## Review Focus

1. **`diskutil` hangs or is missing.** The popover shows the basic figures after at most 5 s, and the app never blocks. Covered by `read`'s timeout. The test `parseWithoutDiskutilKeepsTheBasics` covers the fallback.
2. **A device in no container** (a non-APFS volume, or the startup disk's device spelled differently). The parts are empty and the basics are shown. Test: `parseWithUnknownDeviceKeepsTheBasics`.
3. **Parts that do not sum to the used space.** The bar draws the parts and the free space only, and never overflows: each segment is a fraction of the capacity, and the fractions are clamped to 1. Checked visually in the live test.
4. **A volume ejected while it is the target.** Its scan marks the root unreadable, as for a vanished folder, and the menu drops it the next time it opens.
5. **Malformed snapshot data** gives nil, shown as "Istantanee locali: —" and never as "nessuna". Test: `snapshotsParse`.

---

### Task 1: Core: `VolumeInfo`

**Files:**
- Create: `MacSpaceCore/Sources/MacSpaceCore/Volume/VolumeInfo.swift`
- Create: `MacSpaceCore/Tests/MacSpaceCoreTests/Fixtures/apfs-list.plist`, a copy of the owner's real output.
- Test: `MacSpaceCore/Tests/MacSpaceCoreTests/VolumeInfoTests.swift`. The fixture is loaded with `Bundle.module` if the test target declares resources; otherwise the test inlines it as a string literal. That choice is the builder's, and it goes in the ledger.

**Interfaces:**
- Produces the types in the spec's "Core: `VolumeInfo`", plus:

```swift
public static func parse(containers: Data?, snapshots: Data?, device: String,
                         totalCapacity: UInt64, availableForImportantUsage: UInt64, available: UInt64) -> VolumeInfo
public static func read(volumeAt path: String) -> VolumeInfo?
/// Role display names are the app's (catalog); Core keeps `Role` and the raw `name`.
```

- [ ] **Step 1: Write the failing tests.**
  - `parseOwnersContainer`: with the fixture and device `disk3s5`, the parts are:
    - `.data` with 683165769728 bytes;
    - `.system` with 13760708608;
    - `.preboot` with 10191888384;
    - `.vm` with 7516217344;
    - `.recovery` with 2007969792;
    - `.other` "Altro", only if small parts exist.

    The parts come largest first. `capacity` is the container's `CapacityCeiling`. The sum of the parts plus `CapacityFree` is within 1% of `capacity`.
  - `parseWithUnknownDeviceKeepsTheBasics`: device `disk99s1`. Expected: `parts.isEmpty`, `capacity == totalCapacity`.
  - `parseWithoutDiskutilKeepsTheBasics`: `containers: nil`, and also `Data("x".utf8)`. Expected: empty parts, and the basics.
  - `purgeableClampsAtZero`: available 10, important 5. Expected: `purgeable == 0`. Available 5, important 10. Expected: `purgeable == 5`.
  - `snapshotsParse`:
    - `{Snapshots: []}` gives `[]`;
    - two entries with `SnapshotName` give those two names;
    - garbage gives `nil`.
- [ ] **Step 2: Run them and see them fail.** Run: `cd MacSpaceCore && swift test --filter VolumeInfoTests 2>&1 | tail -5`.
- [ ] **Step 3: Implement.** `read` runs `Process`, waiting on a semaphore with the timeout and terminating the process on timeout.
- [ ] **Step 4: Run the full suite.** Run: `cd MacSpaceCore && swift test 2>&1 | tail -3`. Expected: all pass.
- [ ] **Step 5: Commit.** Message: `feat(core): VolumeInfo: the APFS container's volumes, purgeable space and local snapshots`.

### Task 2: App: popover and volumes in the menu

**Files:**
- Create: `App/MacSpace/Views/VolumePopover.swift`
- Modify: `App/MacSpace/Views/ContentView.swift`, for the disk fact as a button and the volume section in the target menu.
- Modify: `App/MacSpace/ScanModel.swift`, so that `diskAtRoot`, or a new `volumeAtRoot`, also works for a volume target. `DiskUsage.forVolume(at:)` generalises `startupDisk()`.
- Modify: `App/MacSpace/Resources/Localizable.xcstrings`.

**Behaviour:**
1. The disk fact in the path row (`PathRowFactsContent`, the `disk.line` text) becomes a `Button` with `.buttonStyle(.plain)`. Its look is unchanged, it shows an underline on hover, and its help reads "Dettagli del volume". It opens `.popover(arrowEdge: .bottom)`, which holds `VolumePopover(path:, scannedBytes:, unreadable:)`.
2. `VolumePopover`:
   - `.task` reads `VolumeInfo.read(volumeAt:)` in `Task.detached`, with a small spinner meanwhile.
   - It shows the title, the stacked bar (height 10, rounded corners), one row per part with its figure, the counted line under Dati, the purgeable line, the snapshots and the Finder line.
   - Width is fixed at 340. Figures use `.monospacedDigit()`.
   - Colours come from `FusionPalette`: Dati uses the accent tone, the other parts neutral greys, and Libero is drawn as a stroke only.
3. The target menu gets a section titled "Volumi", one item per mounted volume with its localized name. It is read each time the menu opens, through `.onAppear` on the menu content. Picking one sets `target = .folder(url)` and `chosenFolder`.
4. The popover is available for a volume target too: `scansStartupDisk`, or a root that is a mount point.

- [ ] **Step 1: Implement 1–4.**
- [ ] **Step 2: Build Debug and Release** with no new warnings.
- [ ] **Step 3: Live test with the owner.** Follow the GUI rules: back up and restore the defaults, launch with `open -n -g`, quit only our PID, send no input.
  1. Open the popover on the startup disk. Check the figures against `diskutil`, in light and dark.
  2. With a USB stick, if one is at hand: it appears in the menu, is scanned, and its popover shows the basics.
- [ ] **Step 4: Commit.** Message: `feat: volume details popover and mounted volumes in the target menu`.
