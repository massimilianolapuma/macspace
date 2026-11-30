# Quick Look preview (#52)

## Intent

Before moving something to the Trash, seeing what a file is (a photo, a video, a PDF) can matter
more than its name and size. "Mostra nel Finder" (#47) answers that, but leaves the app. The owner
asked for an evaluation first (#52); the recommendation below was approved on 2026-11-30, including
the Trash confirmation sheet ("sì anche nel Cestino, vai").

## Goals

- "Anteprima" in the item context menus of #47: chart elements, largest-items rows, suggestion rows,
  duplicate copy rows; and on the rows of the Trash confirmation sheet.
- "Archivio › Anteprima" (⌘Y, the Finder's Quick Look shortcut) on the selection.
- The standard Quick Look panel (`QLPreviewPanel`, through SwiftUI's `quickLookPreview(_:in:)`),
  with the arrows moving between the items it was opened with.
- VoiceOver: a named action "Anteprima" on the same elements.

## Non-goals

- An inline preview pane (`QLPreviewView`): takes room in a full window for an occasional use.
- Thumbnails in rows (`QLThumbnailGenerator`): decoding cost on thousands of rows, visual noise, and
  on some cloud providers a thumbnail can start a download. Maybe later, for duplicates only.
- The space bar: folder rows in the list are buttons, and space presses a focused button.
- Previews of folders and packages (`.app`, `.photoslibrary`…): Quick Look shows only an icon and a
  summary the app already shows.

## Anti-goals (a failure even if it works)

- A preview that downloads a cloud-only (dataless) file, silently or not.
- A menu item that silently does nothing.
- A preview that changes what the Trash sheet will move, or its checks.

## Approaches

1. **SwiftUI `quickLookPreview(_:in:)` (chosen).** One modifier on the window's root, driven by two
   model properties (the item shown, the items it can move between). Native panel, arrows, zoom,
   full screen, accessibility for free; it runs in Quick Look's own processes, so large files cost
   the app nothing.
2. **`QLPreviewPanel` through the AppKit responder chain** (`acceptsPreviewPanelControl`, a data
   source and delegate). Same panel, more code, and the SwiftUI responder chain makes it fragile.
   Not chosen: the SwiftUI modifier wraps exactly this.
3. Inline `QLPreviewView` or thumbnails: dropped (non-goals).

## Behavior

### What can be previewed

A core rule decides, from an item's `NodeKind` and `NodeFlags`:

| Item | Anteprima |
|---|---|
| a file, symlink or other non-directory, not dataless | available |
| a dataless file (only in the cloud) | shown **disabled**, titled "Anteprima (solo nel cloud)" |
| a directory or a package | **not shown** |
| a removed item (`.removed`) | not shown |

Suggestions and duplicates never hold dataless items (the store leaves them out), so there the rule
only hides folders and packages.

### The menus

- **Chart elements, largest-items rows:** "Anteprima" goes first in the second group, before "Apri"
  (they never both show: one is for files, the other for folders). When the clicked item is in a
  multi-item selection, it previews the selection's previewable items, starting with the clicked
  one, and the title stays "Anteprima".
- **Suggestion rows, duplicate copy rows:** "Anteprima" first in the second group, before "Mostra
  nel grafico". It opens on the row's item; the arrows move between the previewable items of the
  same section (suggestion) or group (duplicate copies).
- **Trash sheet rows:** a context menu with "Anteprima" alone. It opens on the row's item; the
  arrows move between the sheet's previewable items. Rows that stay (withdrawn, open, not allowed)
  can still be previewed. The preview reads nothing the sheet's checks use and changes no state the
  sheet's move uses.
- **Sunburst center:** no "Anteprima" (it is a folder).
- **Archivio › Anteprima (⌘Y):** after "Mostra nel Finder". Previews the selection's previewable
  items, in selection order (ascending `NodeID`). Enabled when the selection is not empty and no
  sheet is up (published like "Mostra nel Finder"). If none of the selected items can be previewed
  (only folders, or only cloud-only files), it beeps (`NSSound.beep()`), like a refused ⌘-click.

### Resolving items

- Paths come from the same place as "Mostra nel Finder": `ScanStore.path(of:)` for chart and list
  items, `path` on suggestion items, duplicate copies and Trash candidates.
- Each URL is checked on disk when the preview opens, off the main actor. Items no longer on disk
  are dropped from the list; if the clicked item itself is gone (or none is left), nothing opens and
  the app beeps.
- No reveal fallback to a folder: previewing a parent folder would be a different item.
- The panel is not refreshed by a later scan; it shows the files as they are on disk.

### Accessibility

Named action "Anteprima" on chart elements, largest-items rows, suggestion rows, duplicate copy rows
and Trash sheet rows, when the rule says "available". Not added for disabled (cloud-only) items.

## Constraints

- Swift 6 strict concurrency. The menu is built synchronously; resolving paths and checking disk
  happen in a `Task`, like "Mostra nel Finder". Disk checks run off the main actor.
- Rules without AppKit (the availability rule, the item list with the clicked item first, dropping
  missing items) live in MacSpaceCore with Swift Testing tests. Views stay thin.
- Chart elements need the node's kind synchronously to hide "Anteprima" on empty folders: the layout
  types (`ArcSegment`, `TreemapTile`) gain the node's `NodeKind`.
- Copy in Italian; new catalog keys added by hand, alphabetically.
- No change to the Trash path, its checks or its sheet state.

## Left to the builder

- Names and shapes of the core types and the model properties driving the panel.
- Whether the panel's state lives in `ScanModel` or in the root view.
- How the arrow list is built for each place, as long as the clicked item is shown first.
- Whether `TrashCandidate` gains the node's flags or the rule is computed when the sheet is built.
