# Duplicates Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On demand, MacSpace finds identical files of at least 1 MB in the shown scan. It lists them as groups in the suggestions panel, with every copy but the original ticked, and moves the ticked ones to the Trash behind a Core guard that always keeps one copy.

**Architecture:**
- **Core.** The store hands over candidates from the tree (`duplicateCandidates`). A pure async `DuplicateFinder` reads attributes, then hashes, through a `FileContentReader` protocol, outside the store actor. `DuplicateGroup` decides the original and the preselection.
- **The Trash.** `ScanStore.trash` and `trashPreview` gain `keeping: [DuplicateGroup]?`, which adds two skip reasons.
- **App.** `ScanModel+Duplicates` runs the search. `DuplicatesSection` in the suggestions panel shows the groups, and the existing confirmation sheet trashes them.

**Tech Stack:** Swift 6, CryptoKit (`SHA256`), Darwin (`getattrlist`, `getxattr`, `fcntl(F_NOCACHE)`, `futimens`, `clonefile` in tests), SwiftUI, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-11-28-duplicates-design.md` (issue #42)

## Global Constraints

- **Values:**
  - `SafetyRules.duplicateMinSize = 1_000_000`, against the tree size;
  - the partial hash covers the first and last 65 536 bytes;
  - the full hash is SHA-256, streamed in 1 048 576-byte chunks;
  - 4 readers at a time.
- **`SafetyRules.duplicateSkippedFolders`**, exact names: `node_modules`, `.venv`, `venv`, `Pods`, `vendor`, `.git`, `DerivedData`, `build`, `.build`, `target`. A candidate is `inProject` when an ancestor directory has a child named `.git`.
- **Candidates** are file nodes (`NodeKind.file`) only, and never:
  - `.removed`, `.dataless` or `.hardLinkDuplicate`;
  - judged `.protected`;
  - a second candidate for the same `(device, inode)`.

  The list is empty until `scanFinished`.
- **Equality** is a SHA-256 over the whole data fork, with equal `ATTR_FILE_DATALENGTH`. Reading never follows symbolic links (`O_NOFOLLOW`, `FSOPT_NOFOLLOW`) and sets `F_NOCACHE`. It restores the access time if reading moved it.
- **The original, by rule B:**
  1. not under `<home>/Downloads` or `<home>/Desktop`;
  2. the oldest creation date;
  3. the shortest path;
  4. path order.
- **Not preselected:**
  - the original, and pure clones of it (same clone ID);
  - `.caution` copies;
  - `inProject` and `hasMetadata` copies;
  - every copy in a clone-only group.
- **`hasMetadata`** is a resource fork length above 0, or the xattr `com.apple.metadata:_kMDItemUserTags` or `com.apple.metadata:kMDItemFinderComment` present.
- **`recoverable`** is the data length times (distinct clone IDs − 1). Groups are sorted by `recoverable` descending, then data length descending, then the first path.
- **Trash guard:**
  - `.changedSinceSearch` when the copy's inode, data length or modification time differ from the record;
  - `.lastCopy` unless another copy of its group is outside the trash set, present, and unchanged against its record.

  It is checked right before each move, after the existing checks.
- **Copy** (Italian, `Localizable.xcstrings` edited by hand, alphabetical insertion):
  - "Cerca duplicati…", "Cerca di nuovo", "Duplicati", "Cerca", "Interrompi";
  - "Trova file identici di almeno 1 MB. Legge il contenuto dei file.";
  - "La ricerca legge il contenuto dei file: può richiedere alcuni minuti e scaldare il Mac. Continuare?";
  - "%@ recuperabili", "%lld copie", "(originale)", "non occupano spazio doppio";
  - "Ricerca dei duplicati… %@ di %@";
  - "Nessun duplicato di almeno 1 MB";
  - "Ricerca interrotta: i risultati possono essere incompleti";
  - "%lld file non leggibili";
  - "Almeno una copia resta";
  - "Cambiato dopo la ricerca", "Ultima copia rimasta".
- **Commits** carry no attribution lines. Never commit `Local.xcconfig`. Leave `docs/macspace-audit.md` and `.impeccable/` alone.

## Review Focus

1. **The user ticks every copy, or the selection holds them all.** One copy always stays. Test: `guardKeepsOneCopy`, which passes every copy of a group.
2. **The kept copy is edited or deleted after the search.** Its ticked copies are no longer duplicates of anything, and must stay. Tests: `guardKeptCopyEdited` and `guardKeptCopyDeleted`.
3. **A file rewritten while it is being hashed.** It must never be grouped on a stale hash. Test: `finderDropsFileChangedWhileHashing`, with a reader that rewrites the file mid-hash.
4. **Thousands of groups**, for example a photo library exported twice. The panel stays responsive: the section shows the first 10 groups, with "Mostra tutti (N)" as the other suggestions do, inside the existing `LazyVStack`. Checked live with a synthetic folder of 2 000 duplicated files.
5. **A scan, an update or a target change starts while searching.** The search is cancelled and its results never land on the new tree. Model guard: `store === self.store`, plus a search number. Checked live.

---

### Task 1: Core: candidates

**Files:**
- Create: `MacSpaceCore/Sources/MacSpaceCore/Duplicates/DuplicateCandidate.swift`
- Create: `MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore+Duplicates.swift`
- Modify: `MacSpaceCore/Sources/MacSpaceCore/Safety/SafetyRules.swift`, to add `duplicateMinSize` and `duplicateSkippedFolders: Set<String>`.
- Test: `MacSpaceCore/Tests/MacSpaceCoreTests/DuplicatesTests.swift`

**Interfaces:**
- Produces:

```swift
public struct DuplicateCandidate: Sendable, Equatable {
    public let node: NodeID; public let path: String; public let device: Int32; public let inode: UInt64
    public let level: SafetyLevel; public let inProject: Bool
}
extension ScanStore { public func duplicateCandidates() -> [DuplicateCandidate] }
```

`duplicateCandidates` walks the tree once from the root:
- it skips a subtree whose directory name is in `duplicateSkippedFolders`;
- it carries `inProject` down once a directory has a child named `.git`;
- it reads the verdict through `judged(_:)`.

The order is tree order.

- [ ] **Step 1: Write the failing tests** in `DuplicatesTests.swift`. Use the `Fixture`, `scanned(_:)` pattern of `LocalCopyTests`: a `ScanStore` and a `Scanner`, then `setEnvironment`.
  - `candidatesKeepLargeFiles`:
    - kept: `a/x.bin` and `b/x.bin` of 2 000 000 bytes;
    - excluded: `small.bin` of 999 999 bytes, `node_modules/m.bin`, `p/.git/objects/o.bin` and `build/b.bin` of 2 MB each;
    - a hard link `c/x.bin` to `a/x.bin` is not listed twice;
    - expected paths are exactly `a/x.bin` and `b/x.bin`.
  - `candidatesMarkProjects`: `proj/.git/HEAD` exists, and `proj/src/data.bin` (2 MB) gives `inProject == true`. `a/x.bin` gives false.
  - `candidatesSkipProtectedAndDataless`: a file under `Library/Mobile Documents` marked dataless is absent (use `tree.insertFlags(.dataless, for:)` through `@testable`), and so is a protected one, for example under an app bundle `X.app/Contents/big.bin`.
  - `candidatesEmptyBeforeScanFinished`: a store before `markScanFinished` returns `[]`.
- [ ] **Step 2: Run them and see them fail.** Run: `cd MacSpaceCore && swift test --filter DuplicatesTests 2>&1 | tail -5`. Expected: a compile failure, because `duplicateCandidates` is not defined.
- [ ] **Step 3: Implement** as the interfaces say.
- [ ] **Step 4: Run them and see them pass.** Then run the full suite: `swift test --skip classifierIsAllocationLight`.
- [ ] **Step 5: Commit.** Message: `feat(core): duplicate candidates from the scan, skipping dependency and build folders`.

### Task 2: Core: `DuplicateFinder` and groups

**Files:**
- Create: `MacSpaceCore/Sources/MacSpaceCore/Duplicates/FileContentReader.swift`, with the protocol, `FileAttributes` and `SystemFileContentReader`.
- Create: `MacSpaceCore/Sources/MacSpaceCore/Duplicates/DuplicateFinder.swift`
- Create: `MacSpaceCore/Sources/MacSpaceCore/Duplicates/DuplicateGroup.swift`
- Test: `MacSpaceCore/Tests/MacSpaceCoreTests/DuplicateFinderTests.swift`

**Interfaces:**
- Consumes: `DuplicateCandidate` (Task 1).
- Produces:

```swift
public struct FileAttributes: Sendable, Equatable {
    public var inode: UInt64; public var length: UInt64; public var modifiedSeconds: Int64; public var modifiedNanoseconds: Int64
    public var created: Int64; public var cloneID: UInt64; public var hasMetadata: Bool
}
public enum ReadFailure: Error, Sendable { case unreadable, changed }
public protocol FileContentReader: Sendable {
    func attributes(_ path: String) -> FileAttributes?            // nil: gone, not a regular file, unreadable
    func hash(_ path: String, partial: Bool, expected: FileAttributes,
              progress: (UInt64) -> Void) throws(ReadFailure) -> [UInt8]   // 32 bytes
}
public struct SystemFileContentReader: FileContentReader { public init() }

public struct DuplicateProgress: Sendable, Equatable { public var done: UInt64; public var total: UInt64 }
public struct DuplicateCopy: Sendable, Equatable, Identifiable {
    public let node: NodeID; public let path: String; public let record: FileAttributes
    public let level: SafetyLevel; public let inProject: Bool; public var id: NodeID { node }
}
public struct DuplicateGroup: Sendable, Equatable, Identifiable {
    public let length: UInt64; public let copies: [DuplicateCopy]   // original first, then path order
    public init(length: UInt64, copies: [DuplicateCopy], home: String)
    public var original: DuplicateCopy { copies[0] }
    public var isCloneOnly: Bool; public var recoverable: UInt64
    public func preselected(_ copy: DuplicateCopy) -> Bool
    public var id: NodeID { original.node }
}
public struct DuplicateSearch: Sendable, Equatable {
    public var groups: [DuplicateGroup]; public var unreadable: Int; public var wasCancelled: Bool
    public var recoverable: UInt64
    public func removing(_ nodes: Set<NodeID>) -> DuplicateSearch   // drops copies; groups under 2 copies vanish
}
public enum DuplicateFinder {
    public static func find(_ candidates: [DuplicateCandidate], home: String, reader: any FileContentReader,
                            progress: @escaping @Sendable (DuplicateProgress) -> Void) async -> DuplicateSearch
}
```

**`SystemFileContentReader`:**
- `attributes` makes one `getattrlist` with `FSOPT_NOFOLLOW` for `ATTR_CMN_OBJTYPE | ATTR_CMN_FILEID | ATTR_CMN_CRTIME | ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME`, plus `ATTR_FILE_DATALENGTH | ATTR_FILE_RSRCLENGTH` and `ATTR_CMNEXT_CLONEID`. It then makes two `getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)` size probes.
- `hash`:
  - opens with `O_RDONLY | O_NOFOLLOW | O_CLOEXEC` and sets `F_NOCACHE`;
  - compares the `fstat` inode, size and modification time with `expected` before and after, throwing `.changed` on any difference;
  - reads either the first and last 65 536 bytes or everything, in 1 MiB chunks, reporting bytes;
  - checks `Task.isCancelled` between chunks;
  - finally, if the `fstat` access time moved, restores it with `futimens([atime, UTIME_OMIT])`.

**`find`:**
1. `attributes` for each candidate. A nil, or an inode that differs from the candidate's, drops it, and an unreadable one counts in `unreadable`.
2. Group by `length`.
3. Partial hash, then full hash, through a `TaskGroup` of at most 4 readers.
4. Build the groups and sort them.

Cancellation returns the groups fully confirmed so far, with `wasCancelled`.

- [ ] **Step 1: Write the failing tests.** Use real temporary files from `Fixture.write(_:data:)` with distinct content.
  - `finderGroupsIdenticalFiles`:
    - three copies of 3 MB of random data, at `Documents/a.bin`, `Downloads/a.bin` and `Desktop/a copy.bin`, plus one different 3 MB file;
    - expected: one group of 3, whose `original.path` ends in `Documents/a.bin`, and `recoverable == 2 * 3_000_000`.
  - `finderSplitsOnPartialHashWithoutFullRead`:
    - two 3 MB files differing in their first byte;
    - a `CountingReader` wrapping `SystemFileContentReader` records `partial: false` calls;
    - expected: no group, and zero full reads.
  - `finderSplitsOnFullHash`: two 3 MB files equal in the first and last 64 KiB but differing at byte 1 500 000. Expected: no group.
  - `finderCountsUnreadable`: a copy with mode `000`. Expected: it drops out, `unreadable == 1`, and the other two still group.
  - `finderDropsFileChangedWhileHashing`: a reader wrapping the system one appends a byte to one copy during its full hash, between the two `fstat`s. Do this through a hook the test reader calls before delegating, and make the system reader re-`fstat` after reading. Expected: that copy is absent.
  - `finderCancelled`: `find` in a `Task` cancelled from the progress callback after the first bytes. Expected: `wasCancelled == true`, no crash, and every returned group verified.
  - `finderProgressReachesTotal`: the last progress has `done == total`, and `total > 0`.
  - `finderKeepsAccessTime`:
    - set a copy's mtime to 2025-01-01 and its atime to 2024-06-01, older than the mtime, so that a read moves it;
    - after `find`, `stat` gives the same atime.
  - `clonesShareCloneID`:
    - `clonefile` copies `Documents/a.bin` to `Documents/clone.bin`, with a third, plain copy `Downloads/a.bin`;
    - expected: the clone is not preselected, the plain copy is, and `recoverable == 3_000_000`.
    - Only clones: `isCloneOnly`, nothing preselected, `recoverable == 0`.
  - `taggedCopyNotPreselected`: `setxattr("com.apple.metadata:_kMDItemUserTags")` on `Downloads/a.bin`. Expected: same group, `hasMetadata == true`, not preselected.
  - `originalRuleB`, pure `DuplicateGroup` init with hand-made records:
    - `Downloads/x`, created 2020, against `Documents/x`, created 2024: `Documents` wins;
    - `A/x` (2024) against `B/x` (2021): `B` wins;
    - equal dates: the shorter path wins, then path order.
  - `preselectionRules`: a `.caution` copy and an `inProject` copy are not preselected.
  - `searchRemoving`: removing one copy of a group of 3 leaves 2. Removing two leaves none, and `recoverable` updates.
  - `groupsSortedByRecoverable`.
- [ ] **Step 2: Run them and see them fail.** Run: `swift test --filter DuplicateFinderTests 2>&1 | tail -5`. Expected: a compile failure.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them and see them pass,** then the full suite.
- [ ] **Step 5: Commit.** Message: `feat(core): find duplicate files by size, partial and full hash, with APFS clones`.

### Task 3: Core: the Trash guard

**Files:**
- Modify: `MacSpaceCore/Sources/MacSpaceCore/Actions/TrashOutcome.swift`, to add `case changedSinceSearch, lastCopy` to `TrashSkip`.
- Modify: `MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore+Trash.swift`, adding `keeping groups: [DuplicateGroup]? = nil`:
  - to the public `trash(_:environment:…)`;
  - to the internal `trash` overloads;
  - to `trashPreview`.
- Test: add to `DuplicatesTests.swift`.

**Interfaces:**
- Consumes: `DuplicateGroup`, `DuplicateCopy.record` and `FileContentReader.attributes` (Task 2). The guard reads current attributes with `SystemFileContentReader().attributes`, injectable through an internal parameter `attributes: (String) -> FileAttributes?`.

**Behaviour:** for each item in the move loop, after `blocker` and only when `groups` is given:
1. Find its group by node.
   - An item in no group is skipped as `.changedSinceSearch`, because the duplicates mode only trashes copies.
2. Its current inode, length and modification time must equal its record, else `.changedSinceSearch`.
3. Some other copy of the group must be outside `ids`, not `.removed`, and equal its record, else `.lastCopy`.

`trashPreview` reports the same reasons.

- [ ] **Step 1: Write the failing tests:**
  - `guardKeepsOneCopy`: a group of 3, all three passed. Expected: 2 moved, 1 skipped `.lastCopy`. The skipped one is the last in the loop order, meaning `topMost`'s largest-first order, by name on ties.
  - `guardKeptCopyEdited`: the original is rewritten after the search (its mtime moves), and both other copies are passed. Expected: both skipped `.lastCopy`, nothing moved.
  - `guardKeptCopyDeleted`: the original is removed from disk. Expected: the same.
  - `guardChangedSinceSearch`: a passed copy is rewritten. Expected: it is skipped `.changedSinceSearch`, and the rest move.
  - `guardPreviewAgrees`: `trashPreview` with `keeping:` gives the same reasons as `trash` on `guardKeepsOneCopy`'s input.
  - `trashWithoutGroupsUnchanged`: the existing behaviour without `keeping:`. Expected: the existing suite stays green.
- [ ] **Step 2: Run them and see them fail.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run the full suite.**
- [ ] **Step 5: Commit.** Message: `feat(core): trash duplicates only while another unchanged copy stays`.

### Task 4: App: search, section, trash

**Files:**
- Create: `App/MacSpace/ScanModel+Duplicates.swift`, with the state, `startDuplicateSearch()`, `cancelDuplicateSearch()`, ticks and `requestDuplicateTrash()`.
- Create: `App/MacSpace/Views/Sidebar/DuplicatesSection.swift`
- Modify:
  - `App/MacSpace/ScanModel.swift`: the stored state; clear it in `install` and `swap` and when an update starts;
  - `ScanModel+Trash.swift`: pass `keeping:` when `pendingDuplicateGroups` is set, and after the move apply `search.removing(moved)`;
  - `Views/Sidebar/SuggestionsView.swift`: the section after the groups, also shown when there are no other suggestions;
  - `Views/Trash/TrashConfirmationSheet.swift`: the preview with `keeping:`;
  - `SafetyText.swift`: the two skip texts;
  - `Resources/Localizable.xcstrings`.

**Behaviour:**
1. **State.** `enum DuplicatesState { case idle, searching(DuplicateProgress), found(DuplicateSearch) }`, plus `duplicateSearchNumber: Int` and the task.
   - The search starts when the scan is settled and no update runs.
   - It asks the store for the candidates, then runs `DuplicateFinder.find` in `Task.detached(priority: .utility)`.
   - Progress hops to the main actor, throttled to 10 per second.
   - The result lands only if `store === self.store` and the number still matches.
   - Cancel ends it with `wasCancelled`. A scan, an update or a target change cancels it, and the state goes back to `.idle`.
2. **Ticks.**
   - `isTicked(copy, in group)` is `suggestionTicks[node] ?? group.preselected(copy)`.
   - `canTick(copy, in group)` is false when ticking would leave no unticked copy in the group.
3. **The section**, following `SuggestionSection`'s look:
   - **idle:** the explanation line and "Cerca duplicati…", which opens an `.alert` with the warning, "Annulla" and "Cerca";
   - **searching:** a determinate `ProgressView` with "Ricerca dei duplicati… X di Y" and "Interrompi";
   - **found:**
     - a header "Duplicati" with "%@ recuperabili", which highlights all copies on click, and "Cerca di nuovo";
     - the note "Ricerca interrotta…" when cancelled, and "%lld file non leggibili" when some were;
     - the group rows, each with a disclosure, the name, "%lld copie" and the size or "non occupano spazio doppio". The first group starts expanded. The first 10 groups show, then "Mostra tutti (N)";
     - copy rows with a toggle (disabled, help "Almeno una copia resta", when `!canTick`), the path relative to the home, "(originale)" on the original, and a click that reveals the copy;
     - "Sposta nel Cestino…" for all ticked copies;
     - with no groups, "Nessun duplicato di almeno 1 MB".
4. **Trash.** `requestDuplicateTrash()` sets `pendingDuplicateGroups` to the groups that hold ticked copies, then `pendingTrash` through the existing `requestTrash(_:)`. Both clear when the sheet closes.

- [ ] **Step 1: Implement 1–4.**
- [ ] **Step 2: Build Debug and Release** with no warnings. Run: `xcodebuild -project MacSpace.xcodeproj -scheme MacSpace -configuration Release build 2>&1 | grep -E "warning:|error:|BUILD"`. Expected: `** BUILD SUCCEEDED **` and no warnings.
- [ ] **Step 3: Live test with the owner.** Follow the GUI rules (back up and restore the defaults, `open -n -g`, quit only our PID, capture only our window). Use a test folder in the home:
  - 3 copies of a file across `Documents`, `Downloads` and `Desktop`;
  - a Finder duplicate, which is a clone;
  - a tagged copy;
  - a `node_modules` copy;
  - for Review Focus 4, 2 000 small duplicated files of 1.1 MB.

  Check the warning, the progress, "Interrompi", the layout in light and dark, the trash, the groups updating, and that a rescan cancels a running search.
- [ ] **Step 4: Commit.** Message: `feat: find duplicates on demand and trash the extra copies from the suggestions`.
