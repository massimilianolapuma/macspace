# Moved Folders Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A folder moved (renamed) since a baseline is treated as changed with its whole subtree, both by the refresh at launch and by the Trash's content check.

**Architecture:**
- `SystemChangeHistory` switches to file-level FSEvents with extended data. It folds events into changed folders as they arrive, and collects the inodes of renamed directories.
- `PathChanges.folders` carries those inodes as `moved`.
- The refresh reader forces moved folders, and everything below them, to disk.
- The Trash's step 8 walks moved folders inside the item on disk, as new content.

**Tech Stack:** Swift 6, CoreServices FSEvents, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-11-28-moved-folders-design.md` (issue #34)

## Global Constraints

- **Stream flags:** `kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagUseExtendedData`. The inode is read from `kFSEventStreamEventExtendedFileIDKey`.
- **Folding.** Each event folds into its parent folder, plus its own path when the event has `ItemIsDir` or an untrusting flag. Flags are OR'd per folder.
- **Moved.** A moved directory is an event with `ItemRenamed` and `ItemIsDir` that carries a `fileID`.
- **Memory.** Never keep one entry per file event: memory scales with the folders and the moved directories.
- **Timeouts:** the refresh waits 30 s and `trash` 5 s, as today.
- **Unchanged guarantees:** the asked spelling, the untrusted cases (global flags, untrusting at/above/below, case- and Unicode-folded matches) and the cookie barrier.
- **Commits** carry no attribution lines. Never commit `Local.xcconfig`. Leave `docs/macspace-audit.md` and `.impeccable/` alone.

## Review Focus

1. **A move out of the scanned root and back** (Put Back into a folder target). The old-path rename event lies inside the root, so the inode is reported. Test: `refreshRereadsAFolderPutBack` (Task 2), with the history answer built as the real one would build it.
2. **The cookie with file-level events.** The replayed `mkdir` of the cookie folder must not count as the cookie: only `<cookie folder>/cookie` after `HistoryDone` does. Every existing live test in `ChangeHistoryTests` exercises it, since a wrong barrier makes them flaky or untrusted.
3. **An untrusting event on a file**, for example `MustScanSubDirs` on a file path. Its own path is kept, so the at/above/below rule still applies. Test: `untrustingFlagsAtAboveOrBelowUntrustThePath` keeps passing through the folded path.
4. **A moved directory found by inode where the tree holds the node twice** (a hard-linked directory cannot exist on APFS, but inode 0 is "unknown"). Inode 0 is never treated as moved. Test: in `trashSeesContentAddedWhileAFolderWasAway`, a node with inode 0 is not walked.
5. **Time.** Walking the tree for moved inodes under a big item respects the deadline and yields `.containsUnverified`. Test: `movedWalkRespectsTheDeadline` (Task 3), with `contentBudget: .zero` and a non-empty `moved`.

---

### Task 1: History: file-level events, folded, with moved inodes

**Files:**
- Modify: `MacSpaceCore/Sources/MacSpaceCore/Scan/ChangeHistory.swift`
- Modify, for compilation only: `MacSpaceCore/Sources/MacSpaceCore/Snapshot/Refresh.swift` and `MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore+Changes.swift`, the pattern matches on `.folders`.
- Test: `MacSpaceCore/Tests/MacSpaceCoreTests/ChangeHistoryTests.swift`

**Interfaces:**
- Produces:

```swift
public enum PathChanges: Sendable, Equatable {
    case folders(Set<String>, moved: Set<UInt64> = [])
    case untrusted
}
// SystemChangeHistory.Event gains `var inode: UInt64? = nil` (a moved directory's inode, else nil).
// `changes(at:real:in:)` adds an event's inode to `moved` when the event lies at or below `real`.
```

- [ ] **Step 1: Write the failing tests**
  - `renamedFolderReportsItsInode` (live, in the suite):
    - fixture `a/d/x`, then `baseline(fx)`;
    - `rename(a/d, a/d2)`;
    - expected: the answer for `a` is `.folders(f, moved: m)` with `m.contains(inode of a/d2)` and `f.contains(a)`.
  - `movedInodesMapUnderThePath` (pure):
    - events `Event(path: "/private/v/a/d", flags: renamed|isDir, inode: 7)` and `Event(path: "/private/v/b/e", flags: renamed|isDir, inode: 8)`;
    - expected: `changes(at: "/v/a", real: "/private/v/a", …) == .folders(["/v/a/d"], moved: [7])`.
- [ ] **Step 2: Run them and see them fail.** Run: `cd MacSpaceCore && swift test --filter ChangeHistoryTests 2>&1 | tail -5`. Expected: compile error.
- [ ] **Step 3: Implement.**
  - The stream flags are as in Global Constraints. The callback reads an `NSArray` of dictionaries (path, `fileID`).
  - The `Collector` folds into `[String: FSEventStreamEventFlags]` plus a list of `(path, inode)` for moved directories.
  - The cookie is the event `cookieFolder + "/cookie"` seen after `HistoryDone`.
  - `events(since:realPaths:)` returns the folded entries as `[Event]`.
- [ ] **Step 4: Run the full suite.** Run: `cd MacSpaceCore && swift test 2>&1 | tail -3`. Expected: all pass (411 + 2). The live `ChangeHistoryTests` and `realHistoryCatchesNewContent` are green.
- [ ] **Step 5: Measure a day.** Add an opt-in benchmark `historyDayQuery`, gated by `MACSPACE_BENCH`:
  - it asks `/` for the changes since `FSEventsGetLastEventIdForDeviceBeforeTime(dev, now - 86400)`, with a 60 s timeout;
  - it prints the seconds, the folder count, the moved count and the peak footprint.

  Record the numbers in the ledger.
- [ ] **Step 6: Commit.** Message: `feat(core): change history from file-level events, folded per folder, with moved directories' inodes`.

---

### Task 2: Refresh: moved folders read from disk with their subtree

**Files:**
- Modify: `MacSpaceCore/Sources/MacSpaceCore/Snapshot/Refresh.swift`
- Modify: `App/MacSpace/ScanModel.swift` (the `.incremental` pattern)
- Test: `MacSpaceCore/Tests/MacSpaceCoreTests/RefreshTests.swift`

**Interfaces:**
- Consumes: `PathChanges.folders(_, moved:)` (Task 1).
- Produces:
  - `RefreshPlan.incremental(changed: Set<String>, moved: Set<UInt64> = [])`;
  - `SavedScan.listingReader(changed: Set<String>, moved: Set<UInt64> = [], disk:)`. A folder whose saved node's inode is in `moved` (and non-zero), or whose parent was forced, is read by `disk`, and its subfolders are remembered as forced.

- [ ] **Step 1: Write the failing tests** (`refresh(...)` helper gains `moved:`):
  - `refreshRereadsAFolderMovedAwayAndBack`:
    - save `P/A/sub/old.txt`;
    - then `mv P/A P/A.tmp`, write `P/A.tmp/sub/New.photoslibrary/x`, `mv P/A.tmp P/A`;
    - changed `["P"]`, moved `[inode(P/A)]`;
    - expected: `read ⊇ {"P", "P/A", "P/A/sub"}`, and `node(atPath: P/A/sub/New.photoslibrary/x) != nil`.
  - `refreshRereadsAFolderPutBack`: the same, but `mv P/A <other fixture>/A`, edit there, then move it back.
  - `planCarriesMoved`: `FakeChangeHistory(answer: .folders(["/x"], moved: [5]))` gives `.incremental(changed: ["/x"], moved: [5])`.
- [ ] **Step 2: Run and see them fail.** Run: `cd MacSpaceCore && swift test --filter RefreshTests 2>&1 | tail -5`.
- [ ] **Step 3: Implement.** The waiting map's value becomes `(node: NodeID?, forced: Bool)`. Update the app's pattern to pass `moved` to `listingReader`.
- [ ] **Step 4: Run the suite and build the app.**
  - Run: `cd MacSpaceCore && swift test 2>&1 | tail -3`. Expected: all pass.
  - Run: `xcodebuild … -configuration Debug -derivedDataPath build/dd34 build`. Expected: `BUILD SUCCEEDED`.
- [ ] **Step 5: Commit.** Message: `feat(core): a refresh reads folders moved since the snapshot from disk, with their subtree`.

---

### Task 3: Trash: moved folders inside the item judged on disk

**Files:**
- Modify: `MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore+Changes.swift` (`contentBlocker`)
- Test: `MacSpaceCore/Tests/MacSpaceCoreTests/TrashChangesTests.swift`, and the live end-to-end test in `ChangeHistoryTests.swift`

**Interfaces:**
- Consumes: `PathChanges.folders(_, moved:)`.
- In `contentBlocker`, after the changed folders: for every directory node at or below the item whose inode is non-zero and in `moved`, run `walk(tree.path(of: node), context: tree.context(node), flags: tree.flags(node), …)`. Check the deadline while collecting those nodes.

- [ ] **Step 1: Write the failing tests:**
  - `trashSeesContentAddedWhileAFolderWasAway`:
    - scan `P/A/sub/old.txt`;
    - `mv P/A P/A.tmp`, add `P/A.tmp/sub/New.photoslibrary/x`, `mv P/A.tmp P/A`;
    - history `.folders([P, P/A.tmp/sub], moved: [inode(A)])`;
    - expected: `trash([P])` and `trash([P/A])` each skip `.containsProtected(.photosLibrary)` and move nothing.
  - `movedWalkRespectsTheDeadline`: the same set-up, with `contentBudget: .zero`. Expected: `.containsUnverified`.
  - `realHistoryCatchesContentAddedWhileAFolderWasAway` (live, with `SpyChangeHistory`): the same move away, add and move back, after the scan. Expected: the skip is `.containsProtected(.photosLibrary)`, and the spy's answer is `.folders`, not `.untrusted`.
- [ ] **Step 2: Run and see them fail.** Run: `cd MacSpaceCore && swift test --filter "TrashChangesTests|realHistoryCatchesContentAddedWhileAFolderWasAway" 2>&1 | tail -5`.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run the full suite.** Run: `cd MacSpaceCore && swift test 2>&1 | tail -3`. Expected: all pass.
- [ ] **Step 5: Commit.** Message: `fix(core): the Trash's content check judges folders moved since the scan on disk (#34)`.
