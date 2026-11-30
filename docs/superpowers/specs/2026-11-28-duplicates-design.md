# Duplicates — Design (plan 4, part 5)

## Intent

Main spec §5.5:

> **Duplicates — on demand only**: a "Cerca duplicati…" button shows a warning first (reads file contents, may take minutes and warm up the Mac; continue?). Algorithm: group by size → partial hash → full hash; ignore files < 1 MB; detect APFS clones and label them "non occupano spazio doppio"; cancellable at any time with progress.

Results appear among the suggestions and go to the Trash through the normal confirmation sheet (§5.6). The owner wants to see, for each set of identical files, which copy stays and which go, and to free the space with a few clicks without ever losing the last copy.

## Owner's decisions (2026-11-28)

- **Which copy stays by default (B).** In each group every copy is ticked except the "original":
  1. a copy outside `~/Downloads` and `~/Desktop` is preferred;
  2. then the oldest by creation date.
- **Presentation (A).** Groups in the suggestions panel, each one expandable to show its copies, the original marked, and a checkbox per copy:

```
Duplicati · 3,2 GB recuperabili          [Cerca di nuovo]
▾ video.mov · 3 copie · 1,8 GB
   ☐ Documenti/Progetti/video.mov      (originale)
   ☑ Download/video.mov
   ☑ Scrivania/video copia.mov
▸ foto.zip · 2 copie · 900 MB
▸ setup.pkg · 2 copie · non occupano spazio doppio
```

- **Project folders (A).** These folders, and everything below them, are left out of the search: `node_modules`, `.venv`, `venv`, `Pods`, `vendor`, `.git`, `DerivedData`, `build`, `.build`, `target`. A copy inside a project, meaning below a folder that holds a `.git`, is shown but never ticked. Groups are sorted by space recoverable.

## My calls (stated to the owner, not objected to)

- **Clones are found by clone ID**, `ATTR_CMNEXT_CLONEID` from `getattrlist`: two pure clones share it. Private size is not used for this, because it is also ~0 for files held by a local (Time Machine) snapshot, which would mislabel them.
- **Cloud-only files (`.dataless`) are left out.** Reading them would download them.
- **The creation date** is read from disk during the search (`ATTR_CMN_CRTIME`). The tree keeps only the last use.
- **At least one copy always stays.** In each group, the last unticked copy cannot be ticked. Core enforces the same rule again when trashing.
- **A group made only of pure clones** has nothing ticked, since trashing frees nothing. A copy that is a pure clone of the original is not ticked either.
- **Each copy is re-checked right before the Trash.** If it changed after the search, it is skipped and reported.
- **"Size" is the content's length** (`ATTR_FILE_DATALENGTH`), read from disk for the candidates only. A copy compressed by APFS and a plain copy of the same file then match. The tree's allocated size only picks the candidates (≥ 1 MB), and the snapshot format does not change (builder check).
- **"Identical" means the data fork.** A copy that carries Finder tags, a Finder comment or a resource fork is shown in its group but never ticked: trashing it could lose what the other copies lack (builder check).

## Goals

- **"Cerca duplicati…"** at the end of the suggestions panel, with one line saying what it does. It shows a warning first:
  - "La ricerca legge il contenuto dei file: può richiedere alcuni minuti e scaldare il Mac. Continuare?"
  - the buttons are "Annulla" and "Cerca".
- **The search:**
  - It runs over the files of the current scan: regular files of at least 1 MB, never protected, never cloud-only, never a second hard link to a file already counted.
  - It groups by size, then by a partial hash, then by a full hash.
  - It is cancellable at any time and shows its progress as bytes read out of bytes to read, with "Interrompi".
- **The result** is a "Duplicati" section, as in the sketch:
  - its header gives the total recoverable and a "Cerca di nuovo" button;
  - each group row gives the name, the number of copies, and the size of one copy, or "non occupano spazio doppio" when every copy is a clone of the others;
  - copies are listed original first, then by path;
  - the section has its own "Sposta nel Cestino…" for the ticked copies of all its groups;
  - with nothing found, it reads "Nessun duplicato di almeno 1 MB".
- **After a move to the Trash**, trashed copies drop out of their groups, and a group left with one copy disappears. No new search is needed.

## Non-goals

- Similar but not identical files (photos, re-encoded videos).
- Duplicate folders as units. Folders are found only as their files.
- Replacing duplicates with clones or hard links ("dedupe in place").
- Saving results in the snapshot. They live for the session, for the shown scan.
- Searching automatically. The search only ever runs when the user asks.

## Anti-goals

- **Trashing every copy of a file.** Core refuses to trash a copy unless another copy of its group stays, still present and unchanged.
- **Calling two different files identical.** Equality is decided only by a full-content hash (SHA-256) over the entire file, with equal sizes.
- **Downloading cloud files, or reading outside the scan's boundary** (its device set and its root).
- **Blocking the app.** Reading runs off the main actor and outside the store actor. The UI stays responsive and the store keeps answering.

## Design

### Core

**Candidates** come from the store, as `ScanStore.duplicateCandidates() -> [DuplicateCandidate]`. A candidate has:
- its node, path, tree size, device and inode;
- its verdict level;
- `inProject`, true when an ancestor directory holds a child named `.git`.

The method keeps only:
- file nodes with tree size ≥ `SafetyRules.duplicateMinSize` (1 000 000 bytes);
- nodes not flagged `.removed`, `.dataless` or `.hardLinkDuplicate`;
- nodes whose verdict is not `.protected`;
- nodes with no ancestor named in `SafetyRules.duplicateSkippedFolders` (`node_modules`, `.venv`, `venv`, `Pods`, `vendor`, `.git`, `DerivedData`, `build`, `.build`, `target`; exact names);
- one candidate per `(device, inode)`.

It is refused, returning empty, until `scanFinished`.

**`DuplicateFinder`** is a pure async function over the candidates, with a file reader behind a protocol so tests can count reads:

```swift
public static func find(_ candidates: [DuplicateCandidate], reader: any FileContentReader,
                        progress: @Sendable (DuplicateProgress) -> Void) async -> DuplicateSearch
```

1. **Read the attributes.** One `getattrlist` per candidate (`FSOPT_NOFOLLOW`) reads:
   - the data length, the modification time and the creation date;
   - the inode and the clone ID;
   - the resource fork length.

   One `getxattr` size probe checks `com.apple.metadata:_kMDItemUserTags` and `com.apple.metadata:kMDItemFinderComment`. A candidate whose inode no longer matches the tree, or that is no longer a regular file, drops out. These values are the record the Trash guard checks against.
2. **Group by data length.** Lengths with one candidate drop out.
3. **Partial hash.** SHA-256 over the first and last 64 KiB. Groups that split to one drop out.
4. **Full hash.** SHA-256 over the whole file, streamed in 1 MiB chunks. A file whose `fstat` length or modification time differs from step 1's, before or after reading, drops out as changed.

How files are read:
- with `F_NOCACHE`, so the search does not push other data out of memory;
- a few files at a time (4 readers);
- the access time is kept: if reading moved it, it is set back.

Behaviour:
- A file that cannot be opened or read drops out of its group and is counted in `DuplicateSearch.unreadable`.
- `Task` cancellation stops the search. It returns the groups confirmed so far and is marked `wasCancelled`.
- Progress counts the bytes of steps 3 and 4 against their totals, known once each step starts.
- The groups come sorted by `recoverable`, then by size.

**`DuplicateGroup`** holds its data length and its copies. Each `DuplicateCopy` carries:
- node, path, inode, data length and modification time, as read in step 1;
- its creation date;
- its clone ID;
- its verdict level;
- `inProject`;
- `hasMetadata`, true when it has tags, a comment or a resource fork.

The group also gives:
- `original`, by the owner's rule B: outside `~/Downloads` and `~/Desktop` first, then the oldest creation date, then the shortest path, then path order;
- `isCloneOnly`, true when every copy shares one clone ID;
- `preselected(copy)` is false for:
  - the original, and a pure clone of the original;
  - a `.caution` copy;
  - an `inProject` copy;
  - a `hasMetadata` copy;
  - any copy in a clone-only group.

  It is true otherwise.
- `recoverable`: the data length, times the number of distinct clone IDs minus one.

**The Trash guard.** `ScanStore.trash` gains a duplicates mode, `trash(_ ids:, keeping groups: [DuplicateGroup], …)`. Every existing re-check still applies. In addition, a copy is skipped:
- with `.changedSinceSearch` when its inode, data length or modification time differ from the group's record;
- with `.lastCopy` unless at least one other copy of its group is outside the set, still present, and unchanged against the group's record.

The checks run right before each move, in order, so that the copies of one group cannot all go.

### App

- **`ScanModel`** keeps the duplicates state: none, searching (with progress and a cancel), or found (`DuplicateSearch`).
  - It is cleared when the shown scan is replaced (`install`/`swap`), and when an update starts.
  - The search starts only when the scan is settled and no update runs.
  - After a trash, groups drop removed copies and the section re-renders.
- **The suggestions panel** gains the "Duplicati" section after the other groups.
  - Header click highlights all copies of all groups in the chart. A copy click reveals it, as for other suggestions.
  - Group rows expand and collapse; the largest group starts expanded.
  - The toggle of the last unticked copy is disabled, with help "Almeno una copia resta".
- **Trash** goes through `pendingTrash` and `TrashConfirmationSheet`, passing the groups, so that Core applies the guard. The sheet shows freed space through the private size, as today, and the two new skip reasons in the result.

**Copy** (Italian, catalog edited by hand):
- "Cerca duplicati…", "Cerca di nuovo", "Duplicati", "Cerca", "Interrompi";
- "Trova file identici di almeno 1 MB. Legge il contenuto dei file.";
- "La ricerca legge il contenuto dei file: può richiedere alcuni minuti e scaldare il Mac. Continuare?";
- "%@ recuperabili", "%lld copie", "(originale)", "non occupano spazio doppio";
- "Ricerca dei duplicati… %@ di %@";
- "Nessun duplicato di almeno 1 MB";
- "Ricerca interrotta: i risultati possono essere incompleti";
- "%lld file non leggibili";
- "Almeno una copia resta";
- the skip reasons "Cambiato dopo la ricerca" and "Ultima copia rimasta".

## Amendments (build and final review)

- **"Another copy stays" is judged at each move**, in order. Passing every copy of a group moves all but the last.
  - If the kept original is edited or deleted after the search, one of the remaining identical copies may still go, and the last one stays, so the data is never lost.
- **The 1 MB threshold is on the tree's allocated size.** A 999 999-byte file occupies more than 1 MB on disk.
- **The access time is read before opening.** APFS moves it on open, not on read, and it is set back after hashing.
  - Other processes on this Mac (indexing, security scanning) read new files within seconds anyway.
- **A `.git` file also marks a project**, for worktrees and submodules (final review).
- **The Trash sheet keeps the duplicates groups it opened with,** and refuses to move if the request changed meanwhile. A duplicates move never runs without the guard (final review I1).
- **Copies' paths are shown from the analysed folder,** or from the home.
- **A foreign copy is never trusted to stay (#62).** A copy is foreign when another user could remove, replace or truncate it (`FileAttributes.isForeign`, read with the other attributes):
  - the file's owner (`st_uid`) is neither the user (`geteuid()`) nor root;
  - its folder's owner is neither the user nor root, since a folder's owner can unlink any entry, or chmod the folder, at any time;
  - its folder can be written by its group or anyone without the sticky bit (e.g. `~/Public/Drop Box`);
  - the file itself can be written by its group or anyone.

  Root is trusted: it can already remove any of the user's copies, and distrusting it would only block real cases (a pkg in `~/Downloads` and a root-owned copy under `/Library`).

  The owner and modes are read through the folder's descriptor (`open` with `O_DIRECTORY | O_NOFOLLOW`, `fstat`, `fstatat`), on the inode `getattrlist` read; a file replaced in between drops out as changed. A folder that cannot be opened counts as open to others.

  How a foreign copy is handled:
  - It is never the original while a copy of the user's own exists, and it is listed after them. Rule B applies within each kind.
  - The Trash guard never counts it as the copy that stays, whether it was foreign at the search or is now. A group whose remaining copies are all foreign keeps its last own copy as `.lastCopy`.
  - Otherwise preselection is unchanged: a foreign copy may still go to the Trash while one of the user's own stays.
  - A group of foreign copies only has nothing ticked and recovers nothing, since the guard keeps them all.

  **Known limit: volumes with "Ignore ownership" (`MNT_IGNORE_OWNERSHIP`)**, typical for external drives. On them, every file and folder reports the mount's owner, usually the user, so a copy another local user wrote there is not detected as foreign, and only the mode rules apply. This is left as is on purpose. The ownership facts on such a volume carry no information. Treating every copy on it as foreign would make duplicates on external drives never movable. Writing to such a drive also needs physical access or a share, which is outside the local-user attack #62 closes.

## Tests (Core)

**`duplicateCandidates`:**
- it keeps files ≥ 1 MB sharing a size;
- it excludes:
  - files under 1 MB;
  - protected, dataless and removed files, and hard-link duplicates;
  - anything below `node_modules`, `.git` or `build`;
- it marks `inProject` below a folder that holds `.git`;
- it keeps one per inode;
- it is empty before `scanFinished`.

**`DuplicateFinder`, on real temporary files:**
- identical files group together;
- same size, different start: split by the partial hash, and the full hash is never read (counted through the reader);
- same start and end but a different middle: split only by the full hash;
- an unreadable file drops out and is counted;
- cancellation returns the partial result, marked;
- progress ends at the total;
- the access time is unchanged after the search;
- a file rewritten between the attribute read and the hash drops out as changed;
- copies with equal data but one carrying a Finder tag group together, and the tagged one has `hasMetadata`;
- an `inProject` copy, and a `hasMetadata` copy, are not preselected;
- the groups come sorted by `recoverable`.

**Clones:**
- a `clonefile` copy shares its clone ID;
- `isCloneOnly` and the preselection follow from it;
- `recoverable` counts distinct clone IDs.

**`original`:**
- a copy in `Documents` wins over an older copy in `Downloads`;
- among copies outside those folders, the oldest wins;
- the ties fall to the shortest path, then path order.

**Trash guard:**
- trashing every copy of a group trashes all but one and skips the rest as `.lastCopy`;
- a copy modified after the search is `.changedSinceSearch`;
- a kept copy deleted after the search makes its group's ticked copies `.lastCopy`;
- otherwise duplicates move through the existing trash path, recorded by `RecordingDiskActions`.

**Live check with the owner:**
- a folder of test files with copies in Downloads, and a Finder duplicate (a clone);
- the warning, the progress, cancel, the result layout in light and dark, the trash, and the groups updating.

## Left to the builder

- The exact layout of the section, the group rows and the progress, within the Fusion style.
- The number of readers and the chunk sizes, within the stated bounds.
- Whether "Cerca duplicati…" also appears when there are no other suggestions. Expected: yes, it does.
