# Remove local copy — Design (plan 4, part 4)

## Intent

Main spec §5.6:

> **Remove local copy** (cloud items only): separate button and its own confirmation ("Il file resta su iCloud/<provider>; verrà riscaricato quando lo apri"). Uses the system eviction API for iCloud items (`FileManager.evictUbiquitousItem(at:)`); for third-party File Provider locations use the supported system mechanism if one is available to non-provider apps — if not, the builder documents the limitation and the app only shows the warning + a "Mostra nel Finder" button (Finder offers "Rimuovi download"). Never fall back to deleting.

§5.5, suggestion 4:

> **Copie locali di file nel cloud** — large downloaded cloud-synced items; action = "Rimuovi solo la copia locale" (not Trash).

The owner said to build both the iCloud action and the third-party fallback as the spec says (2026-11-28).

## Findings (recon, 2026-11-28)

- **iCloud Drive.** `FileManager.evictUbiquitousItem(at:)` is public and documented for iCloud items.
- **Third-party File Provider** (OneDrive, Dropbox, Google Drive, under `~/Library/CloudStorage`). A non-provider app has no public way to evict their items:
  - `NSFileProviderManager.evictItem` is only for the provider that owns the domain;
  - `fileproviderctl` on macOS 27 has no evict command;
  - the Finder's "Rimuovi download" is the documented route.

  This is the documented limitation. For these items the app shows the warning and "Mostra nel Finder".
- **What the owner has.** The owner's Mac has OneDrive (`CloudStorage/OneDrive-…`). Whether iCloud Drive holds downloaded files is unknown: `Mobile Documents` cannot be read from the terminal (TCC).

## Goals

- A **"Rimuovi copia locale…"** button in the selection bar, shown when the selection holds cloud-synced items that take local space. It sits beside "Sposta nel Cestino…".
- A **confirmation sheet** of its own, which lists:
  - the iCloud items with their local size and the total, under the text "I file restano su iCloud Drive; verranno riscaricati quando li apri.", and a "Rimuovi copia locale" button;
  - the third-party items under "<provider>: MacSpace non può rimuovere la copia locale. Nel Finder usa «Rimuovi download».", each with "Mostra nel Finder".

  Afterwards the sheet reports what was freed, and what was skipped and why.
- **A core action that re-checks each item right before evicting it**, and skips with a reason whatever fails:
  - the item must still be there and unchanged (same inode);
  - it must still be judged `.cloudSynced` by iCloud Drive;
  - it must not be open;
  - every file in it with local data must be fully uploaded (`ubiquitousItemIsUploaded`).

  Then it calls `evictUbiquitousItem`, re-reads the sizes on disk, and updates the tree in place.
- **Suggestion 4, "Copie locali di file nel cloud".** It lists files of at least 50 MB with local data in cloud-synced places (iCloud Drive and its synced Desktop/Documents, `~/Library/CloudStorage/*`), largest first, at most 50. Its action is "Rimuovi solo la copia locale…", which opens the same sheet, not the Trash.

## Non-goals

- Downloading again, or pinning ("Keep downloaded").
- Undocumented mechanisms for third-party providers.

## Anti-goals

- **Deleting anything.** Eviction is the only write, and it applies only to iCloud items whose data is uploaded.
- **Evicting a file not yet uploaded, or one in use.**
- **Evicting from a snapshot shown at launch, or during an update.** The store refuses, as `trash` does: `scanFinished` stays false, and the app makes it unavailable while an update runs.

## Design

### Core

**`DiskActions`** gains a second method:

```swift
func evictLocalCopy(_ path: String) throws
```

`SystemDiskActions` calls `FileManager.default.evictUbiquitousItem(at:)`. The test double records the call, and shrinks each regular file below the path to 0 bytes, to stand in for the freed data.

**`CloudStatus`** is a new protocol:

```swift
func isUploaded(_ path: String) -> Bool?
```

- It returns nil when unknown.
- `SystemCloudStatus` reads `URLResourceValues.ubiquitousItemIsUploaded`.
- The test double answers from a set.

**`FileTree.resize(_ id: NodeID, to bytes: UInt64)`** applies to files. It changes the size and moves the difference through every ancestor's size, category total and age total, as `credit` does. Its counterpart `insertFlags` marks the file dataless.

**`ScanStore.localCopies(_ ids: Set<NodeID>) -> [LocalCopy]`** takes the top-most items that are judged `.cloudSynced` and hold local bytes (tree size above 0, not dataless). Each one carries:
- its node, name and path;
- its local size;
- its provider (the verdict's owner);
- `isICloud`, true when the owner is `SafetyTables.iCloudDriveName`.

**`ScanStore.evictLocalCopies(_ ids: Set<NodeID>, actions: DiskActions, cloud: CloudStatus, openFiles: @Sendable () -> OpenFileSet) -> EvictOutcome`** is refused until `scanFinished`. For each item of `localCopies(ids)`:

1. A third-party item is skipped with `.notICloud(provider)`.
2. Its `stat` must give the same inode as the tree: otherwise `.changed`, and a missing item is `.gone`.
3. Open (`OpenFileSet.use`): `.open`.
4. Every non-dataless file node at or below it must be uploaded (`cloud.isUploaded == true`). Otherwise `.notUploaded`, or `.unverified` when the answer is nil.
5. `actions.evictLocalCopy(path)`. If it throws, the item is skipped with `.failed(message)`.
6. Each file node at or below is `stat`ed again; `resize` sets it to its new allocated size, and `.dataless` is marked when the file system says so.

The freed amount is the difference before and after. The outcome lists `evicted: [(node, name, freed)]` and `skipped: [(node, name, reason)]`.

**`SuggestionKind.cloudCopies`.** Its candidates are the file nodes under:
- `~/Library/Mobile Documents`;
- the synced home folders (`environment.syncedFolderKeys`);
- `~/Library/CloudStorage`.

A candidate needs size ≥ 50 MB, no `.dataless` and no `.removed`, and a verdict whose reason is `.cloudSynced`. They are sorted largest first and capped at 50. Its items are not preselected, since this is no Trash suggestion; the app's tick still drives the action.

### App

- **The selection bar** gets "Rimuovi copia locale…" (bordered, secondary). It shows when `localCopies(selection)` is non-empty, which the model computes with the selection.
- **The suggestions panel**, for `.cloudCopies`, swaps its "Sposta nel Cestino…" for "Rimuovi solo la copia locale…".
- **`LocalCopySheet`** handles the confirmation and the result, in the style of the Trash sheet but much smaller.
  - The move button is disabled while `trashUnavailableReason` is set; the reasons are the same as the Trash's.
  - After the action, the views and the suggestions refresh.
- **"Mostra nel Finder"** uses `NSWorkspace.shared.activateFileViewerSelecting([url])`.
- **Copy** (Italian, catalog edited by hand):
  - "Rimuovi copia locale…", "Rimuovi copia locale", "Rimuovi solo la copia locale…";
  - "Copie locali di file nel cloud";
  - "I file restano su iCloud Drive; verranno riscaricati quando li apri.";
  - "%@: MacSpace non può rimuovere la copia locale. Nel Finder usa «Rimuovi download».";
  - "Mostra nel Finder";
  - "Liberati %@";
  - the skip reasons: "Non è su iCloud Drive", "Cambiato dopo l'analisi", "Non più presente", "In uso", "Non ancora caricato su iCloud", "Stato di caricamento sconosciuto", "Non riuscito: %@".

## Amendments (final review)

- **A folder is never evicted as a whole (C1).** Its regular files are listed on disk at eviction time, not taken from the tree. Every one must be uploaded, and each is evicted on its own, its upload checked again right before. The tree could otherwise miss a file saved after the scan, or call a file cloud-only that was downloaded and edited since.
- **An iCloud item must also be held by iCloud now (`isUbiquitousItem`) to be offered, listed or evicted (I2).** The Desktop and Documents sync detection can be wrong when a `CloudDocs/Desktop` folder is left behind.
- **"Annulla" is disabled while the action runs**, and a spinner shows (I4).

## Tests (Core)

- **`resize`.** A file shrinks and every ancestor's size, category and age totals move with it. This is checked against a fresh tree built with the new size.
- **`localCopies`.** Given a fixture with an injected environment (iCloud synced home folders), it picks:
  - a cloud-synced file and folder, with `isICloud` set;
  - a `CloudStorage/OneDrive-X` file, with provider "OneDrive" and `isICloud` false.

  It excludes non-cloud items and dataless ones.
- **`evictLocalCopies`**, each with `RecordingDiskActions`:
  - success: the recorded path, the file shrunk, the tree updated, the freed bytes;
  - each skip reason (provider, changed, gone, open, not uploaded, unknown);
  - refused before `scanFinished` and on a restored store;
  - never calls `moveToTrash`.
- **The suggestion.** It includes cloud files of at least 50 MB, excludes smaller, dataless and non-cloud ones, caps at 50 and sorts by size.

The app is checked live with the owner:
- on an iCloud Drive file, if they have one: a test file they create, evicted, then opened again;
- on a OneDrive file: the sheet shows "Mostra nel Finder", and nothing changes on disk.

## Left to the builder

- The sheet's layout, within the Fusion style.
- The selection bar's arrangement when both buttons show.
