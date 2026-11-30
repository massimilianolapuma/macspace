# Show in Finder and item context menu (#47) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A right-click menu on every item (chart elements, sunburst center, largest-items rows, suggestion rows, duplicate rows) with "Mostra nel Finder", "Copia percorso" and the existing actions, plus "Archivio › Mostra nel Finder" (⌘⇧R).

**Architecture:**
- Two pure rules go in MacSpaceCore: which items a menu acts on, and the reveal and copy paths, falling back to the nearest existing ancestor.
- `ScanModel` turns node IDs into paths and does the AppKit calls.
- Small shared SwiftUI menu views are attached with `.contextMenu` in each place. The chart's menu target is kept in its pointer layer.

**Tech Stack:** Swift 6, SwiftUI (macOS), Swift Testing, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-11-29-show-in-finder-design.md`

## Global Constraints

- **Concurrency and warnings.**
  - Swift 6 strict concurrency.
  - No warnings in Debug or Release.
  - `ScanStore` is an actor. Menus are built synchronously, and actions that need paths start a `Task`.
- **Strings.**
  - User-facing strings are Italian.
  - New keys go in `App/MacSpace/Resources/Localizable.xcstrings` by hand, in case-insensitive alphabetical order.
  - New keys: "Copia percorso", "Copia %lld percorsi", "Mostra %lld elementi nel Finder", "Mostra nel grafico".
  - Reused keys, which already exist: "Mostra nel Finder", "Apri", "Seleziona", "Deseleziona", "Spunta", "Togli la spunta", "Sposta nel Cestino…", "Rimuovi solo la copia locale…".
- **Nothing moves from a menu.** "Sposta nel Cestino…" and "Rimuovi solo la copia locale…" only call the existing `requestTrash…` and `requestLocalCopy` functions, which open the confirmation sheets.
- **No menu on merged elements.** A merged element (node nil) gets no `.contextMenu` content, and neither does an empty chart area.
- **Menu bar item.** "Mostra nel Finder" with ⌘⇧R, in Archivio after "Analisi completa".
- **Build and test commands.**
  - After adding files: `xcodegen generate`.
  - Core tests: `cd MacSpaceCore && swift test --skip classifierIsAllocationLight`.
  - App builds:
    - `xcodebuild -project MacSpace.xcodeproj -scheme MacSpace -configuration Debug build`
    - `xcodebuild -project MacSpace.xcodeproj -scheme MacSpace -configuration Release build`
    - Both are expected to end with `BUILD SUCCEEDED` and no `warning:` lines from `App/`.

## Review Focus

1. **Chart menu target after the pointer leaves.** Opening a menu ends the hover, so `model.hovered` becomes nil. The menu must still act on the element right-clicked. Check that the pointer layer's `menuTarget` is not reset on `.ended`. This is a live check (Task 3, step 6).
2. **Right-click on a selected item while the selection holds several items.** The menu must say "Mostra N elementi nel Finder" and act on all of them. An item inside a selected folder, but not selected itself, acts alone. This is pinned by the `menuTargets…` tests (Task 1).
3. **Vanished paths, and a scan shown from a snapshot.** A reveal must open the nearest existing folder, never nothing. When a file and its sibling are both gone, the shared parent appears once. This is pinned by the `revealPaths…` tests (Task 1).
4. **"Sposta nel Cestino…" while the trash is unavailable.** During a scan, a refresh, or before the apps index is ready, the menu item is disabled. A protected single target is disabled too. Check by reading the menus against `trashUnavailableReason`.
5. **Duplicate row menu.** The trash action passes `keeping: [group]`. "Spunta" is disabled on the last unticked copy (`canToggle`). Check by reading `DuplicateRowMenu`.

---

### Task 1: Menu rules in MacSpaceCore

**Files:**
- Create: `MacSpaceCore/Sources/MacSpaceCore/Actions/ItemMenuRules.swift`
- Test: `MacSpaceCore/Tests/MacSpaceCoreTests/ItemMenuRulesTests.swift`

**Interfaces:**
- Produces:
  - `public enum ItemMenuRules`
  - `public static func targets(clicked: NodeID, selection: Set<NodeID>) -> [NodeID]`: the selection sorted ascending when `clicked` is in it and it has more than one item, else `[clicked]`.
  - `public static func revealPaths(_ paths: [String], exists: (String) -> Bool) -> [String]`:
    - each path is kept if it exists, else replaced by its nearest existing ancestor;
    - `"/"` is the last resort;
    - duplicates are dropped and first-seen order is kept.
  - `public static func pasteboardText(_ paths: [String]) -> String`: unique paths, sorted, joined with `"\n"`, no trailing newline.

- [ ] **Step 1: Write the failing tests**

```swift
import Testing
@testable import MacSpaceCore

/// The item context menu (#47): what it acts on, and the paths it reveals or copies.
@Test func menuTargetsUseSelectionWhenClickedIsInIt() {
    #expect(ItemMenuRules.targets(clicked: 7, selection: [9, 7, 3]) == [3, 7, 9])
}

@Test func menuTargetsActAloneOtherwise() {
    #expect(ItemMenuRules.targets(clicked: 7, selection: []) == [7])
    #expect(ItemMenuRules.targets(clicked: 7, selection: [7]) == [7])
    // Not selected itself (maybe inside a selected folder): alone, as in the Finder.
    #expect(ItemMenuRules.targets(clicked: 7, selection: [3, 9]) == [7])
}

@Test func revealPathsKeepExisting() {
    let paths = ["/Users/a/x.mov", "/Users/a/y"]
    #expect(ItemMenuRules.revealPaths(paths, exists: { _ in true }) == paths)
}

@Test func revealPathsFallBackToNearestExistingAncestor() {
    let existing: Set = ["/Users/a", "/Users"]
    let exists = { existing.contains($0) }
    #expect(ItemMenuRules.revealPaths(["/Users/a/gone/deep.txt"], exists: exists) == ["/Users/a"])
    // Two vanished siblings: their folder once.
    #expect(ItemMenuRules.revealPaths(["/Users/a/b/1", "/Users/a/b/2"], exists: exists) == ["/Users/a"])
    #expect(ItemMenuRules.revealPaths(["/Volumes/Gone/f"], exists: { _ in false }) == ["/"])
}

@Test func pasteboardTextSortedOnePerLine() {
    #expect(ItemMenuRules.pasteboardText(["/b", "/a", "/b"]) == "/a\n/b")
    #expect(ItemMenuRules.pasteboardText(["/only"]) == "/only")
}
```

- [ ] **Step 2: Run the tests to verify they fail.**
  - Run: `cd MacSpaceCore && swift test --skip classifierIsAllocationLight --filter ItemMenuRulesTests`
  - Expected: a compile failure, "cannot find 'ItemMenuRules' in scope".
- [ ] **Step 3: Implement `ItemMenuRules` in `ItemMenuRules.swift`.**
  - Find ancestors with `(path as NSString).deletingLastPathComponent` until it returns `"/"`.
  - Doc comments link the spec rules.
- [ ] **Step 4: Run the full core suite.** Expected: all tests pass.
- [ ] **Step 5: Commit**

```bash
git add MacSpaceCore/Sources/MacSpaceCore/Actions/ItemMenuRules.swift MacSpaceCore/Tests/MacSpaceCoreTests/ItemMenuRulesTests.swift
git commit -m "feat(core): rules for the item context menu's targets and paths (#47)"
```

### Task 2: Model actions and "Archivio › Mostra nel Finder"

**Files:**
- Create: `App/MacSpace/ScanModel+Finder.swift`
- Modify:
  - `App/MacSpace/MacSpaceApp.swift`: add a button to the `ScanCommands` group, a `RevealAction`, and a `FocusedValues` entry.
  - `App/MacSpace/Views/ContentView.swift`: add `.focusedSceneValue` next to `goUp`/`fullScan`, plus `canReveal`.

**Interfaces:**
- Consumes: `ItemMenuRules.targets`, `.revealPaths`, `.pasteboardText` (Task 1).
- Produces, on `ScanModel` (all `@MainActor`, as the type):
  - `func menuTargets(for node: NodeID) -> [NodeID]` = `ItemMenuRules.targets(clicked: node, selection: selection)`.
  - `func revealInFinder(_ ids: [NodeID])`:
    - looks up paths through `store.path(of:)` in a `Task`;
    - skips nils;
    - drops the result if `store` changed meanwhile;
    - then calls `revealInFinder(paths:)`.
  - `func revealInFinder(paths: [String])`:
    - computes `ItemMenuRules.revealPaths(paths, exists: FileManager.default.fileExists(atPath:))`;
    - if the result is not empty, calls `NSWorkspace.shared.activateFileViewerSelecting` with file URLs.
  - `func copyPaths(_ ids: [NodeID])`: same lookup as above, then `copyPaths(paths:)`.
  - `func copyPaths(paths: [String])`:
    - `NSPasteboard.general.clearContents()`, then `setString(ItemMenuRules.pasteboardText(paths), forType: .string)`;
    - does nothing for an empty list.
  - `func revealSelectionOrCenter()`: `revealInFinder(selection.isEmpty ? [center] : selection.sorted())`.
- Produces in `MacSpaceApp.swift`:
  - `struct RevealAction: Equatable`, the same shape as `GoUpAction`, calling `model.revealSelectionOrCenter()`.
  - `@Entry var revealInFinder: RevealAction?`.

- [ ] **Step 1: Write `ScanModel+Finder.swift` with the functions above.**
- [ ] **Step 2: Add the menu-bar item to `ScanCommands`.**
  - Place it after "Analisi completa", with a `Divider()` between them.
  - Code: `Button("Mostra nel Finder") { reveal?() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(reveal == nil)`, where `@FocusedValue(\.revealInFinder) private var reveal`.
- [ ] **Step 3: Publish the action in `ContentView`.**
  - Code: `.focusedSceneValue(\.revealInFinder, canReveal ? RevealAction(model: model) : nil)`.
  - `canReveal` is `model.hasScan && model.pendingTrash == nil && model.trashReport == nil && model.pendingLocalCopy == nil && !showOnboarding && !choosingFolder`.
- [ ] **Step 4: Check the build.**
  - Run `xcodegen generate`, then build Debug and Release.
  - Expected: `BUILD SUCCEEDED` for both, and no warnings from `App/`.
- [ ] **Step 5: Commit**

```bash
git add App/MacSpace/ScanModel+Finder.swift App/MacSpace/MacSpaceApp.swift App/MacSpace/Views/ContentView.swift MacSpace.xcodeproj/project.pbxproj
git commit -m "feat: Archivio › Mostra nel Finder (⌘⇧R) on the selection or the folder shown (#47)"
```

### Task 3: Context menu on chart elements, the sunburst center and largest-items rows

**Files:**
- Create: `App/MacSpace/Views/ItemMenus.swift`
- Modify:
  - `App/MacSpace/Views/Sunburst/SunburstPointerLayer.swift`
  - `App/MacSpace/Views/Treemap/TreemapPointerLayer.swift`
  - `App/MacSpace/Views/BiggestListView.swift` (`BiggestRow`)
  - `App/MacSpace/Views/ChartAccessibility.swift`
  - `App/MacSpace/Views/Sunburst/SunburstView.swift:110` and `App/MacSpace/Views/Treemap/TreemapView.swift:84`, to add the accessibility actions
  - `App/MacSpace/Resources/Localizable.xcstrings`

**Interfaces:**
- Consumes: the `ScanModel+Finder` functions (Task 2), plus the existing `drill(into:)`, `toggleSelection`, `isSelectable`, `isInsideSelection`, `requestTrash(_:)`, `requestTrashOfSelection()`, `trashUnavailableReason` and `verdicts`.
- Produces in `ItemMenus.swift`:
  - `struct FinderMenuItems: View`, with `count: Int`, `reveal: () -> Void` and `copy: () -> Void`.
    - It shows "Mostra nel Finder" and "Copia percorso" when `count == 1`.
    - It shows "Mostra \(count) elementi nel Finder" and "Copia \(count) percorsi" otherwise.
    - Later tasks reuse it.
  - `struct NodeContextMenu: View`, with `model: ScanModel`, `node: NodeID` and `hasChildren: Bool`. It lays out the spec's "Chart elements and largest-items rows" menu:
    - The targets are `model.menuTargets(for: node)`.
    - "Apri" is shown only if `targets.count == 1 && hasChildren`.
    - "Seleziona"/"Deseleziona" follows `model.selection.contains(node)`. It is disabled when `!model.isSelectable(node) || model.isInsideSelection(node)`.
    - "Sposta nel Cestino…" uses `requestTrash([node])` for a single target and `requestTrashOfSelection()` for several. It is disabled when `trashUnavailableReason != nil`, and also, for a single target, when `verdicts[node]?.level == .protected`.
  - `struct CenterContextMenu: View`, with `model: ScanModel`. It holds `FinderMenuItems(count: 1)` acting on `[model.center]`.
  - `enum ChartMenuTarget: Equatable { case nothing, center, node(NodeID, hasChildren: Bool) }`.
- Produces in `ChartAccessibility.swift`:
  - `func finderActions(reveal: @escaping () -> Void, copy: @escaping () -> Void) -> some View`, adding the named actions "Mostra nel Finder" and "Copia percorso".

- [ ] **Step 1: Write `ItemMenus.swift`** with the types above.
- [ ] **Step 2: Wire the pointer layers.** In each layer:
  - Add `@State private var menuTarget: ChartMenuTarget = .nothing`.
  - Set it in `updateHover()` from the same hit test, mapping:
    - the center to `.center` (sunburst only);
    - a segment or tile with `node != nil` to `.node(node, hasChildren:)`;
    - a merged element or empty space to `.nothing`.
  - Never reset it in the hover's `.ended` branch.
  - Add `.contextMenu { switch menuTarget { case .center: CenterContextMenu(model:); case let .node(n, c): NodeContextMenu(model:, node: n, hasChildren: c); case .nothing: EmptyView() } }`.
- [ ] **Step 3: Wire the list rows.** Add `.contextMenu { NodeContextMenu(model: model, node: row.id, hasChildren: canOpen) }` to `BiggestRow`.
- [ ] **Step 4: Add the accessibility actions.**
  - Add `.finderActions` to the segment and tile accessibility elements and to `BiggestRow`. The actions are `model.revealInFinder([id])` and `model.copyPaths([id])`, on the element alone.
  - Only for non-nil nodes: guard as `chartOpenAction` does.
- [ ] **Step 5: Add the strings and build.**
  - Add "Copia percorso", "Copia %lld percorsi" and "Mostra %lld elementi nel Finder" to the catalog, then check it is valid JSON with `plutil -lint`.
  - Run `xcodegen generate`, then build Debug and Release.
  - Expected: `BUILD SUCCEEDED`, no warnings.
- [ ] **Step 6: Live check by the owner** (Release build, launched per the project's GUI rules):
  - a right-click on a segment, a tile, the center and a list row shows the right menu;
  - "Mostra nel Finder" selects the item in the Finder;
  - ⌘-select two items, then right-click one of them: the menu says "Mostra 2 elementi nel Finder";
  - "altri file" shows no menu.
- [ ] **Step 7: Commit**

```bash
git add App/MacSpace/Views/ItemMenus.swift App/MacSpace/Views/Sunburst/SunburstPointerLayer.swift App/MacSpace/Views/Treemap/TreemapPointerLayer.swift App/MacSpace/Views/BiggestListView.swift App/MacSpace/Views/ChartAccessibility.swift App/MacSpace/Views/Sunburst/SunburstView.swift App/MacSpace/Views/Treemap/TreemapView.swift App/MacSpace/Resources/Localizable.xcstrings MacSpace.xcodeproj/project.pbxproj
git commit -m "feat: context menu with Mostra nel Finder on chart elements and list rows (#47)"
```

### Task 4: Context menu on suggestion and duplicate rows

**Files:**
- Modify:
  - `App/MacSpace/Views/ItemMenus.swift`
  - `App/MacSpace/Views/Sidebar/SuggestionsView.swift` (`SuggestionItemRow`, and its caller, which must pass the suggestion's `kind`)
  - `App/MacSpace/Views/Sidebar/DuplicatesSection.swift` (`DuplicateCopyRow`)
  - `App/MacSpace/Resources/Localizable.xcstrings`

**Interfaces:**
- Consumes: `FinderMenuItems` (Task 3), `revealInFinder(paths:)` and `copyPaths(paths:)` (Task 2), plus the existing `reveal(_:)`, `isTicked`, `setTicked`, `canToggle`, `requestTrash(_:)`, `requestTrash(_:keeping:)`, `requestLocalCopy(_:)` and `trashUnavailableReason`.
- Produces in `ItemMenus.swift`:
  - `struct SuggestionRowMenu: View`, with `model`, `item: SuggestionItem` and `kind: SuggestionKind`, laid out as follows:
    - `FinderMenuItems(count: 1)` acting on `[item.path]`;
    - a divider;
    - "Mostra nel grafico", calling `model.reveal(item.id)`;
    - "Spunta"/"Togli la spunta", calling `setTicked(item, !isTicked(item))`;
    - a divider;
    - for `kind == .cloudCopies`, "Rimuovi solo la copia locale…", calling `requestLocalCopy([item.id])`; otherwise "Sposta nel Cestino…", calling `requestTrash([item.id])`.
    - Both are disabled when `trashUnavailableReason != nil`.
  - `struct DuplicateRowMenu: View`, with `model`, `copy: DuplicateCopy` and `group: DuplicateGroup`. It has the same layout, with these differences:
    - "Mostra nel grafico" calls `model.reveal(copy.node)`.
    - "Spunta" is disabled when `!model.canToggle(copy, in: group)` and the copy is unticked.
    - "Sposta nel Cestino…" calls `requestTrash([copy.node], keeping: [group])`.

- [ ] **Step 1: Write both menus in `ItemMenus.swift`.**
- [ ] **Step 2: Attach them.**
  - Add `.contextMenu { SuggestionRowMenu(...) }` to `SuggestionItemRow` and `.contextMenu { DuplicateRowMenu(...) }` to `DuplicateCopyRow`.
  - Add `.finderActions` to both rows' accessibility elements, acting on their path.
- [ ] **Step 3: Add the string and build.**
  - Add "Mostra nel grafico" to the catalog and run `plutil -lint`.
  - Build Debug and Release. Expected: `BUILD SUCCEEDED`, no warnings.
- [ ] **Step 4: Run the full core suite.** Expected: all tests pass.
- [ ] **Step 5: Live check by the owner.**
  - On a suggestion row, a duplicate row and an iCloud row, the right-click menu shows the spec's items.
  - The iCloud row has no "Sposta nel Cestino…".
  - "Sposta nel Cestino…" opens the confirmation sheet.
- [ ] **Step 6: Commit**

```bash
git add App/MacSpace/Views/ItemMenus.swift App/MacSpace/Views/Sidebar/SuggestionsView.swift App/MacSpace/Views/Sidebar/DuplicatesSection.swift App/MacSpace/Resources/Localizable.xcstrings
git commit -m "feat: context menu on suggestion and duplicate rows (#47)"
```
