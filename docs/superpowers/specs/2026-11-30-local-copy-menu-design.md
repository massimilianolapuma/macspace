# "Rimuovi solo la copia locale…" in the item menu (#54)

## Intent

The owner found during the #39/#47 checks that removing a cloud item's local copy is reachable only
from the selection bar and the iCloud suggestions, not from the right-click menu of the chart and
the largest-items list (#47). They want it there too, shown only where it can act (option 1 of the
issue, chosen 2026-11-30; design approved 2026-11-30).

## Goals

- "Rimuovi solo la copia locale…" in the context menu of sunburst segments, treemap tiles and
  largest-items rows (the first 20 and the expanded list of #55), after "Sposta nel Cestino…".
- Shown only for an item that `ScanStore.localCopies` would list: judged `.cloudSynced`, holding
  local data (not removed, not dataless, size > 0, file or folder), and for iCloud Drive, held by
  iCloud (`isUbiquitous`). A folder qualifies when it holds local data; the sheet lists what goes.
- When the clicked item is selected with others, the item acts on the selection, as "Sposta nel
  Cestino…" does, and is shown when the selection holds such an item (the selection bar's rule).
- It opens the existing local-copy sheet (`requestLocalCopy`); disabled while
  `trashUnavailableReason != nil`.
- VoiceOver: a named action "Rimuovi solo la copia locale" on the same elements and rows.

## Non-goals

- Changing the sheet, the eviction or the suggestions.
- Third-party providers' eviction (the sheet keeps sending them to the Finder).

## Anti-goals

- The item shown on something it cannot act on, or an item that opens nothing.
- Refreshes slowed by asking iCloud about every shown item on every refresh.

## Approaches

1. **A "local copy" bit from the snapshot** (chosen by the owner): the store marks, among the items
   it returns (snapshot and list pages), those with local data in a cloud; the menu reads it
   synchronously.
2. Show it for anything under a cloud root and let the sheet say "nothing to remove": rejected by
   the owner (an item that does nothing).
3. Ask when the menu opens: impossible, SwiftUI builds the menu synchronously.

## Decisions

- **Cost.** `isUbiquitous` reads a resource value per item. The store caches the answer per node,
  dropped whenever verdicts are (`dropVerdicts`, `setEnvironment`, `invalidateVerdicts`), so a
  refresh asks only about items it has not asked about since the last change. The sheet's own
  `localCopies` keeps asking afresh. *(Owner approved.)*
- **Selection.** `ScanModel.selectionHasLocalCopies` replaces the selection bar's private state,
  computed when the selection changes and after an eviction, so the menu and the bar agree.
  *(Owner approved.)*

## Left to the builder

- Names of the snapshot/page field and the cache.
- Where the menu item sits relative to "Sposta nel Cestino…" (after it, in the same group).
