# Show in Finder and item context menu (#47)

## Intent

Today nothing in MacSpace lets the owner see an item in the Finder: not the chart, not the
largest-items list, not the suggestions or the duplicates. "Mostra nel Finder" exists only in the
local-copy sheet. The app has no context menus at all, so the actions it does have (select with
⌘-click, open a folder with a click) are found only by chance.

The owner wants "Mostra nel Finder" **everywhere**, through a right-click menu on every item and a
menu-bar item, and chose a **full context menu** (option B), so the menu also surfaces the actions
that exist today.

## Goals

- A right-click (control-click) menu on: sunburst segments, treemap tiles, the sunburst's center
  disc (the folder shown), largest-items list rows, suggestion rows, duplicate copy rows.
- "Archivio › Mostra nel Finder" (⌘⇧R) in the menu bar.
- Every reveal lands somewhere: an item no longer on disk reveals its nearest existing folder.
- VoiceOver users get "Mostra nel Finder" and "Copia percorso" as actions on the same elements.

## Non-goals

- Quick Look / previews: evaluated separately in #52 (the menu may later gain "Anteprima").
- A context menu on breadcrumb items, the legend, or section headers.
- "Apri con", "Ottieni informazioni", rename, or any action the app does not already have, besides
  "Mostra nel Finder" and "Copia percorso".

## Anti-goals (a failure even if it works)

- The menu acting on an item other than the one right-clicked.
- A menu item that silently does nothing (a reveal of a vanished path, a disabled-looking item that
  is enabled).
- Anything moving to the Trash without the usual confirmation sheet and its checks.

## Approaches

1. **SwiftUI `.contextMenu` everywhere (chosen by the owner).** One shared menu builder used by
   every place. On the chart, the menu acts on the element that was under the pointer, kept in
   the pointer layer's own state so it survives the hover ending when the menu opens. The rules
   (what the menu acts on, the nearest existing folder, the titles' counts) live in MacSpaceCore
   with tests. Least code, one menu, native look; it depends on the hover target, which is the
   element under the pointer at the right-click.
2. **AppKit right-click on the charts.** An `NSView` over the chart hit-tests the right-click's
   location itself; rows stay SwiftUI. Exact without the hover, but two menu implementations and more
   risk to the pointer layer and VoiceOver, which already work. Not chosen.
3. AppKit menus everywhere: dropped, much more code for the same result.

## The menus

### Chart elements and largest-items rows

```
Mostra nel Finder
Copia percorso
───────────────
Apri                     only a folder with children; only for a single target
Seleziona / Deseleziona  the clicked item only
───────────────
Sposta nel Cestino…
```

### Sunburst center (the folder shown)

The sunburst's center disc only. The treemap has no center (it draws tiles only); its folder shown
is reached through "Archivio › Mostra nel Finder" when nothing is selected. *(My call: giving the
treemap's background a menu would break the "empty area does nothing" rule.)*

```
Mostra nel Finder
Copia percorso
```

### Suggestion rows and duplicate copy rows

```
Mostra nel Finder
Copia percorso
───────────────
Mostra nel grafico       what a click on the row does today (`ScanModel.reveal`)
Spunta / Togli la spunta
───────────────
Sposta nel Cestino…      this row's item only
```

In the iCloud section (`SuggestionKind.cloudCopies`), which never offers the Trash (#39), the last
item is "Rimuovi solo la copia locale…" instead: `requestLocalCopy([item.id])`, disabled while
`trashUnavailableReason` is non-nil, as the section's footer button. *(My call: it is the existing
action of that section, and option B surfaces existing actions.)*

### No menu

Merged elements ("altri file", node nil) get no menu at all (not an empty or disabled one). A right-click on empty chart area does nothing.

## Rules

- **Targets (chart and largest-items list).** If the right-clicked item is itself in the selection
  (`ScanModel.selection`) and the selection holds more than one item, "Mostra nel Finder", "Copia
  percorso" and "Sposta nel Cestino…" act on the whole selection, and their titles say so: "Mostra
  %lld elementi nel Finder", "Copia %lld percorsi", "Sposta nel Cestino…" (unchanged, the sheet
  lists them). Otherwise they act on the clicked item alone. An item merely inside a selected folder
  is not "in the selection": it acts alone, as in the Finder.
- **Targets (suggestion and duplicate rows).** Always the row's item alone. Ticks are not a
  selection. *(My call: the rows have no visible selection, so a multi-item menu there would act on
  something the owner cannot see.)*
- **Seleziona / Deseleziona** always toggles the clicked item (`toggleSelection`), whatever the
  targets. Hidden for the sunburst center. Disabled when the item cannot be selected
  (`isSelectable` false: the root or a protected item) or lies inside a selected folder
  (`isInsideSelection`).
- **Apri** opens the folder in the chart (`drill(into:)`), shown only for a single target that is a
  folder with children.
- **Sposta nel Cestino…** opens the existing confirmation sheet; nothing moves from the menu itself.
  - Chart and list, single target: `requestTrash([id])`; several: `requestTrashOfSelection()`.
  - Suggestion row: `requestTrash([item.id])`.
  - Duplicate row: `requestTrash([copy.node], keeping: [group])`, so the store's guard keeps one
    copy of the group.
  - Disabled while `trashUnavailableReason` is non-nil (scan running, snapshot being refreshed, apps
    index not ready) and for a protected single target.
- **Spunta / Togli la spunta** is the row's checkbox (`setTicked`); for a duplicate copy it is
  disabled when `canToggle` is false (the last unticked copy of its group).
- **Mostra nel Finder** resolves each target's path (chart and list items through
  `ScanStore.path(of:)`; suggestion and duplicate rows carry `path`), replaces each path that no
  longer exists with its nearest existing ancestor, drops duplicates, and calls
  `NSWorkspace.shared.activateFileViewerSelecting` once with all of them.
  - This covers items moved or trashed since the scan and a scan shown from a saved snapshot.
  - A target whose path the store no longer knows is skipped; if none is left, nothing happens
    (this only occurs when the scan was replaced while the menu was open).
- **Copia percorso** puts the targets' paths, as scanned (not the fallback folders), one per line
  and sorted, on the general pasteboard as plain text.
- **Archivio › Mostra nel Finder (⌘⇧R)** acts on the key window's selection if it is not empty,
  else on the folder shown in the chart. Its title stays "Mostra nel Finder". It is published as a
  focused scene value, like "Cartella superiore": present while a scan is shown and no sheet is up,
  so the item is disabled otherwise. Placed in Archivio, after "Analisi completa". ⌘⇧R is unused in
  the app today.
- **The chart's menu target** is what the pointer was over when the right-click happened. It is
  kept in the pointer layer as "center" (sunburst only), "element (node)" or "nothing",
  updated on every hover update, and not cleared when the hover ends. That way the menu, which opens
  as the pointer leaves the chart, keeps its target. If the chart moves under an open menu, the menu
  still acts on the item it was opened for.
- **Accessibility.** Chart elements (`ChartAccessibility`), largest-items rows, suggestion rows and
  duplicate rows gain named accessibility actions "Mostra nel Finder" and "Copia percorso", acting
  on the element alone. The existing actions (Apri, Seleziona, Spunta, Torna su) stay as they are.

## Constraints

- Swift 6 strict concurrency; `ScanStore` is an actor, so path lookups are async. The menu is built
  synchronously and its actions start a `Task`.
- Copy follows the app's Italian strings. New keys go into `Localizable.xcstrings` by hand,
  alphabetically (case-insensitive).
- Rules that need no AppKit (targets, nearest existing ancestor with an injected `exists` check,
  path ordering) go into MacSpaceCore and are unit-tested with Swift Testing. The views stay thin.
- No change to the Trash path, the store's guards, or the confirmation sheet.

## Left to the builder

- The exact names and shapes of the core types and of the shared menu view.
- Whether the chart's menu target lives in each pointer layer or in a small shared type.
- How the menu-bar action and the context menus share their reveal code.
- Separator placement details, as long as the groups above stay.
