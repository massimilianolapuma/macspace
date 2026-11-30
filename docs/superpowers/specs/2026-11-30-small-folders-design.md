# Reaching small folders (#55)

## Intent

Small items cannot be reached today. The largest-items list shows the 20 largest children of the
folder shown (`ScanModel.biggestLimit`), and both charts merge the smallest siblings into one
"altri" element that cannot be opened. Found by the owner during the #52 live check:
`~/Library/Mobile Documents` (iCloud Drive), light on the Mac because most of it is cloud-only, was
nowhere to be found under Library. The owner chose options 1 + 2 of the issue (2026-11-30) and
approved the design below.

## Goals

- **"Mostra tutti (N)"** at the foot of the largest-items list when the folder shown has more than
  `biggestLimit` children: the list then shows every child, largest first; "Mostra meno" goes back.
- **A click on "altri"** (sunburst segment or treemap tile) shows the items it stands for in the list:
  it opens the folder that holds them if it is not the one shown, expands the list, scrolls to the
  first of them and outlines them briefly.
- Rows past the first 20 are full rows: kind icon, safety marker and lock, checkbox, hover spotlight,
  context menu (#47), click to open a folder.

## Non-goals

- Search by name; "Vai alla cartella" (⌘⇧G). Later issues if needed.
- Opening "altri" as a chart element (a ring of only the merged items).
- Changing the charts' merge rules.

## Anti-goals

- A freeze: a folder with a million children (a cache) must expand without a beachball.
- The list jumping on its own: the expanded state survives refreshes of the same folder.
- A click on "altri" that shows items other than the ones it stands for.

## Approaches

The owner picked 1 + 2 among: "Mostra tutti" in the list (1), "altri" opens (2), search (3), go to
path (4). Combining them keeps one place, the list, where every item can be reached, and lets the
chart point at it; search and go-to-path solve a broader problem and were left out.

## Behavior

### "Mostra tutti"

- Shown at the foot of the list when the folder shown has more than 20 children; titled "Mostra
  tutti (N)" with N the number of children; once expanded, the foot says "Mostra meno".
- Expanded, the list shows every child in `children(of:)` order (size descending, then name), the
  first 20 being the same rows as before.
- **Paging.** Rows load in pages (my call: 500) as the list scrolls near its end, so a folder of a
  million children never sorts or builds a million rows at once. The store keeps the sorted order
  of the folder shown, so later pages cost no new sort. A page asked for a folder no longer shown, or
  a store replaced meanwhile, is dropped.
- **Lifetime.** The expanded state is per folder shown: kept while the folder stays the center
  (refreshes, rescans that keep it), reset when the center changes (drill, go up, breadcrumb, a new
  target). A refresh reloads the pages already loaded, keeping the scroll position.
- Selection, hover, spotlight, menus and VoiceOver work on every row, as on the first 20.

### A click on "altri"

- "altri" stands for the children of its parent that the chart did not draw: in both layouts those
  are the smallest, i.e. the tail of `children(of: parent)` after the siblings drawn. *(A core test
  pins this.)*
- Click on "altri" whose parent is the folder shown: expand the list, scroll to the first merged
  child, outline the merged children (the suggestion header's outline, `highlighted`), which fades
  as for suggestions.
- Click on "altri" deeper in the chart: open its parent first (`drill(into:)`), then the same.
- If the inspector is hidden, it is shown, on the "Elementi" tab.
- ⌘-click on "altri": nothing (merged items cannot be selected), as today. Right-click: no menu, as
  today. The pointer over "altri" becomes a link pointer, like over a folder.
- VoiceOver: "altri" gains the default action "Mostra tutti".

## Constraints

- Swift 6 strict concurrency; `ScanStore` is an actor. Paging and the "altri" → index mapping are
  computed in MacSpaceCore with Swift Testing tests; views stay thin.
- Copy: "Mostra tutti (%lld)", "Mostra meno" (exists), "Mostra tutti" (VO action); catalog by hand.
- Performance: measure expanding a folder of 1,000,000 children (Release): first page on screen within
  the app's 150 ms wait-state budget or behind its wait state; scrolling to the end without stalls.
- No change to the Trash path or the charts' layout.

## Left to the builder

- Names of the store API (a page of rows with their verdicts and the total count) and its cache.
- Page size, as long as the anti-goals hold.
- How the list scrolls to a row (`ScrollViewReader` or `scrollPosition`).
- Whether the expanded state lives in `ScanModel` or the list view, given the lifetime above.
