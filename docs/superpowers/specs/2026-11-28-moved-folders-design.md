# Moved folders in the change history — Design (#34)

## Intent

A folder moved away, changed, and moved back keeps its inode and its path. The change history (`SystemChangeHistory`, #27) reports folders: the parent `P`, for the two renames, and the temporary path `P/A.tmp/…`, for the edits. It never reports `P/A`, so both users of the history keep trusting A's old contents:

- **The refresh at launch (#33).** It reuses A's saved listing and everything below it.
- **The Trash's content check (step 8 of `ScanStore.trash`, #27).** Trashing `A` looks for changed folders at or below `P/A` and finds none. Trashing `P` re-lists `P`, sees `A` with its known inode, and does not look inside. A protected item put into the folder while it was away, such as a Photos library, goes unseen. This happens even while the app is open.

The most common real case is moving a folder to the Trash, then "Put Back". Found by #33's final review (I1). The owner chose to fix it right after #33.

## Goals

- Every folder that was moved (renamed) since the baseline is treated as changed, together with its whole subtree:
  - **the refresh** reads it from disk, with everything below it;
  - **the Trash** judges it and everything below it on disk, as new content.
- Every existing guarantee of `ChangeHistory` holds unchanged: the folders reported, the untrusted cases, the spelling, the cookie barrier.

## Non-goals

- Tracking moves of files. A moved file's old and new parents both get events, and both are re-read already.
- A finer history per subtree. One untrusting event still makes the whole query `.untrusted` (#33's ruling).

## Anti-goals

- **Holding a whole day's file events in memory.** That is about 563 k paths, measured on the owner's Mac. Events are folded into per-folder entries as they arrive.

## Constraints

- **Timeouts.** The refresh query keeps its 30 s timeout. `trash` keeps 5 s, then its fallback walk within 10 s.
- **Measured cost** (2026-11-28, last 24 h on `/`):
  - file-level history: 563 281 events, replayed in 11.0 s;
  - folder-level history: 71 921 events in 9.1 s;
  - every file-level event carried `fileID`;
  - 432 were renamed directories.

## Approaches

1. **File-level history with inodes.** Chosen by the owner. One stream gives both the changed folders and the inodes of moved directories.
2. **Re-read the nearest existing ancestor of every changed path that is gone now.** This catches a rename away and back within the same folder. It misses a move out of the scanned root and back, which is what "Put Back" does for a folder target. It also re-reads a lot for temporary folders.
3. **Document it and live with it.** This is not acceptable, because it can affect the Trash.

## Design

### History

- `SystemChangeHistory` opens its stream with `kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagUseExtendedData`, keeping `NoDefer` and `WatchRoot`.
- **Folding.** Each event is folded, as it arrives, into the folders it says changed:
  - the event's parent folder;
  - the event's own path, when it is about a directory (`ItemIsDir`) or carries an untrusting flag.

  Flags are OR'd per folder.
- **Moved directories.** A directory in an `ItemRenamed` event (`ItemIsDir`) adds its `fileID` to a list of moved directories, kept with its path. Both the old-path and the new-path events carry the inode.
- **Cookie.** The cookie is now seen as the file event `<cookie folder>/cookie` after the replay ends. The cookie folder's own events are ignored, as today.
- **API.** `PathChanges.folders` gains the moved directories:

  ```swift
  case folders(Set<String>, moved: Set<UInt64> = [])
  ```

  The moved set holds the inodes of every renamed directory whose event lies at or below the asked path. A move out of the root is reported at its old path, inside the root, so it counts. Untrusted cases are unchanged.

### Refresh (`SavedScan.listingReader`)

- `RefreshPlan.incremental` carries the moved inodes too.
- A folder whose saved inode is in the moved set is read from disk, and so is every folder below it, which the reader remembers as forced.
- A forced folder never uses a saved listing, even when its own path and identity look unchanged.

### Trash (step 8, `contentBlocker`)

For a folder item `F` with `.folders(changed, moved)`, when `moved` is not empty: every directory node at or below `F` (`F` included) whose inode is in `moved` is walked on disk as new content, from its own path, with its context and flags. This uses the existing `walk`, which judges everything below it.

The tree walk that finds those nodes checks the deadline as it goes. Running out of time gives `.containsUnverified`, as every other step 8 path does.

## Amendments from the final review

- **C1, a directory *above* the asked path that moved away and back.** Example: `P/A` went away and back, and `P/A/sub` is trashed. Such a move untrusts the path, so the Trash walks it on disk. The Trash's history query now reads from the scan root (`changes(…, within: scanRoot)`): only a stream that watches from there delivers the moves of folders above an item.
  - Measured cost of a day's history: 2.9 s under a project folder, 11.0 s under `/`.
  - A Trash shortly after a scan or a refresh reads little. Past the 5 s timeout the existing fallback walk applies (fail-safe).
- **I1, an event the stream gives no readable path for.** It counts as dropped events, so every path is untrusted.
- **I2, an event that does not say it is about a file or a symbolic link** (a folder-level event). It also names its own path.

## Tests

**Live history.**
- `renamedFolderReportsItsInode`:
  - rename `a/d` to `a/d2` after the baseline;
  - expected: the answer for `a` holds `d`'s inode in `moved`, and still reports `a` as changed.

**Refresh.**
- `refreshRereadsAFolderMovedAwayAndBack`:
  - save with `P/A/sub/old.txt`;
  - then `mv P/A P/A.tmp`, add `P/A.tmp/sub/New.photoslibrary/x`, `mv P/A.tmp P/A`;
  - history `.folders([P, P/A.tmp/sub], moved: [inode(A)])`;
  - expected: A and A/sub are read from disk, and the new library is in the tree.
- `refreshRereadsAFolderPutBack`: the same, with the folder moved outside the root and back.

**Trash.**
- `trashSeesContentAddedWhileAFolderWasAway`:
  - after the scan, run the same move away, add and move back;
  - trash `P`, then `P/A`, each with a history answering `moved: [inode(A)]`;
  - expected: both skip `.containsProtected(.photosLibrary)`.
- End to end, with the real history: the same as the trash case, with `SpyChangeHistory`.

**Unchanged.** `ChangeHistoryTests` and `eventsMapToTheAskedSpelling` keep their meaning. Folders still come back in the asked spelling.

## Left to the builder

- **The folded per-folder map.** How it is keyed, provided memory stays per folder, not per file event.
- **Measurement.** Measure the replay time and the peak memory of a day's query on the owner's Mac, and report both in the PR.
