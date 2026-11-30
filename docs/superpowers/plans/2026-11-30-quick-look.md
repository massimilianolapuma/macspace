# Quick Look preview Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** "Anteprima" (the standard Quick Look panel) from the item menus, the Trash sheet rows and Archivio (⌘Y), never for folders, packages or cloud-only files.

**Architecture:** A core rule (`PreviewRules`) decides availability from `NodeKind` + `NodeFlags` and builds the panel's item list (clicked first, missing files dropped). The app drives SwiftUI's `quickLookPreview(_:in:)` on the window root from two `ScanModel` properties; menus and accessibility actions call one model entry point.

**Tech Stack:** Swift 6 strict concurrency, SwiftUI + QuickLook, MacSpaceCore with Swift Testing, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-11-30-quick-look-design.md`

## Global Constraints

- Copy is Italian: "Anteprima", "Anteprima (solo nel cloud)". New catalog keys go into `App/MacSpace/Resources/Localizable.xcstrings` by hand, alphabetically (case-insensitive); validate with `python3 -c 'import json,sys; json.load(open(sys.argv[1]))' App/MacSpace/Resources/Localizable.xcstrings`.
- Core tests: `cd MacSpaceCore && swift test --skip classifierIsAllocationLight`. App build: `xcodebuild -project MacSpace.xcodeproj -scheme MacSpace -configuration Debug build -quiet` (run `xcodegen generate` after adding files; the project is untracked).
- No change to the Trash path, its checks, or the sheet's state.
- Disk checks off the main actor; the menu is built synchronously, its actions start a `Task`.
- No preview ever opens a dataless item.

## Review Focus

1. A chart element whose node is an empty folder (`hasChildren == false`) must not offer "Anteprima" — pinned by `PreviewRules` test on `.directory` plus segments/tiles carrying `kind` (Task 1).
2. A package (`.app`, `.photoslibrary`) in suggestions or the list must not offer "Anteprima" — `previewHidesPackages` (Task 1).
3. ⌘Y on a selection of only folders or only cloud-only files must beep, not open an empty panel — `panelItemsNilWhenNothingLeft` (Task 1), wired in Task 2.
4. The Quick Look panel must appear over the Trash sheet (a SwiftUI sheet is a separate window) — live check in Task 3; if it does not, attach the modifier inside the sheet too (ruling).
5. The file deleted between the scan and the click: the panel must not open on it — `panelItemsNilWhenClickedIsGone` (Task 1).

---

### Task 1: Core rules and kinds

**Files:**
- Create: `MacSpaceCore/Sources/MacSpaceCore/Actions/PreviewRules.swift`
- Create: `MacSpaceCore/Tests/MacSpaceCoreTests/PreviewRulesTests.swift`
- Modify: `MacSpaceCore/Sources/MacSpaceCore/Actions/ChartMenuTarget.swift`, `MacSpaceCore/Tests/MacSpaceCoreTests/ChartMenuTargetTests.swift`
- Modify: `MacSpaceCore/Sources/MacSpaceCore/Layout/SunburstLayout.swift`, `TreemapLayout.swift` (+ their tests)
- Modify: `MacSpaceCore/Sources/MacSpaceCore/Safety/Suggestions.swift`, `Scan/ScanStore+Suggestions.swift` (+ `SuggestionsTests.swift`)

**Interfaces:**
- Produces:
  - `public enum PreviewAvailability: Sendable, Equatable { case available, cloudOnly, hidden }`
  - `PreviewRules.availability(kind: NodeKind, flags: NodeFlags) -> PreviewAvailability`
  - `PreviewRules.panelItems<T: Hashable>(clicked: T?, candidates: [T], exists: (T) -> Bool) -> (shown: T, items: [T])?`
  - `ChartMenuTarget.node(NodeID, hasChildren: Bool, preview: PreviewAvailability)`
  - `ArcSegment.kind: NodeKind`, `TreemapTile.kind: NodeKind` (init param `kind: NodeKind = .file`)
  - `SuggestionItem.preview: PreviewAvailability` (init param `preview: PreviewAvailability = .available`)

- [ ] **Step 1: Write the failing tests** in `PreviewRulesTests.swift`:
  - `previewAvailableForFiles`: `.file`, `.symlink`, `.other` with `[]` → `.available`; `.file` with `[.insidePackage]` → `.available`.
  - `previewCloudOnlyForDataless`: `.file` with `[.dataless]` → `.cloudOnly`.
  - `previewHiddenForFolders`: `.directory` with `[]` → `.hidden`.
  - `previewHidesPackages`: `.directory` with `[.package]` → `.hidden`; `.directory` with `[.package, .dataless]` → `.hidden`.
  - `previewHiddenForRemoved`: `.file` with `[.removed]` → `.hidden`.
  - `panelItemsKeepOrderAndShowClicked`: `panelItems(clicked: 3, candidates: [1, 3, 5], exists: { _ in true })` → `(3, [1, 3, 5])`.
  - `panelItemsDropMissing`: clicked 3, candidates `[1, 3, 5]`, exists `{ $0 != 5 }` → `(3, [1, 3])`.
  - `panelItemsNilWhenClickedIsGone`: clicked 3, candidates `[1, 3]`, exists `{ $0 != 3 }` → `nil`.
  - `panelItemsFirstWhenNoClicked`: clicked `nil`, candidates `[1, 3]`, exists `{ $0 != 1 }` → `(3, [3])`.
  - `panelItemsNilWhenNothingLeft`: clicked `nil`, candidates `[1]`, exists `{ _ in false }` → `nil`; clicked `nil`, `[]` → `nil`.
  - `panelItemsDedupe`: clicked 1, candidates `[1, 1, 2]` → `(1, [1, 2])`.
  Update `ChartMenuTargetTests` to the three-field `.node(…, preview: .available)`; add `chartMenuTargetCarriesPreview`: hovering `.node(4, hasChildren: false, preview: .cloudOnly)` keeps `.cloudOnly` after `.hoverEnded`.
  In `SunburstLayoutTests`/`TreemapLayoutTests`, add `segmentsCarryNodeKind` / `tilesCarryNodeKind`: a fixture tree with one folder and one file at the root → the folder's element has `.directory`, the file's `.file`. In `SuggestionsTests`, add `suggestionItemsCarryPreview`: a suggested folder item → `.hidden`, a suggested file → `.available`.

- [ ] **Step 2: Run to verify they fail**
  Run: `cd MacSpaceCore && swift test --skip classifierIsAllocationLight 2>&1 | tail -5`
  Expected: build errors (missing `PreviewRules`, `kind`, `preview`).

- [ ] **Step 3: Implement.** `availability`: `.removed` → hidden; directory (package or not) → hidden; dataless → cloudOnly; else available. `panelItems`: dedupe keeping first-seen order, filter by `exists`, then shown = clicked if present in the filtered list (nil result if clicked given and missing), else the first; nil when the list is empty. Layouts: pass `tree.kind(child)` (or `row.kind`) to `kind` where segments/tiles are built from a node; merged "altri" keeps the default. Suggestions: the store computes `preview` with `PreviewRules.availability(kind: tree.kind(id), flags: tree.flags(id))`.

- [ ] **Step 4: Run to verify they pass** — same command. Expected: all tests pass (previous 479 + new).

- [ ] **Step 5: Update the two pointer layers' `.node(...)` constructions** (`SunburstPointerLayer.swift:112`, `TreemapPointerLayer.swift:85`) to pass `preview: PreviewRules.availability(kind: element.kind, flags: element.flags)`, and `ChartContextMenu`'s `case let .node(node, hasChildren, _)` so the app builds. Run the Debug build. Expected: `** BUILD SUCCEEDED **` (quiet: no output, exit 0).

- [ ] **Step 6: Commit**
```bash
git add MacSpaceCore/Sources/MacSpaceCore/Actions/PreviewRules.swift MacSpaceCore/Tests/MacSpaceCoreTests/PreviewRulesTests.swift MacSpaceCore/Sources/MacSpaceCore/Actions/ChartMenuTarget.swift MacSpaceCore/Tests/MacSpaceCoreTests/ChartMenuTargetTests.swift MacSpaceCore/Sources/MacSpaceCore/Layout/SunburstLayout.swift MacSpaceCore/Sources/MacSpaceCore/Layout/TreemapLayout.swift MacSpaceCore/Tests/MacSpaceCoreTests/SunburstLayoutTests.swift MacSpaceCore/Tests/MacSpaceCoreTests/TreemapLayoutTests.swift MacSpaceCore/Sources/MacSpaceCore/Safety/Suggestions.swift MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore+Suggestions.swift MacSpaceCore/Tests/MacSpaceCoreTests/SuggestionsTests.swift App/MacSpace/Views/Sunburst/SunburstPointerLayer.swift App/MacSpace/Views/Treemap/TreemapPointerLayer.swift App/MacSpace/Views/ItemMenus.swift
git commit -m "feat(core): rules for what Quick Look can preview, and node kinds on chart elements (#52)"
```

### Task 2: The panel and Archivio › Anteprima (⌘Y)

**Files:**
- Create: `App/MacSpace/ScanModel+Preview.swift`
- Modify: `App/MacSpace/ScanModel.swift` (two stored properties), `App/MacSpace/Views/ContentView.swift`, `App/MacSpace/MacSpaceApp.swift`

**Interfaces:**
- Consumes: `PreviewRules.availability`, `PreviewRules.panelItems` (Task 1).
- Produces:
  - `ScanModel.previewShown: URL?`, `ScanModel.previewItems: [URL]`
  - `ScanModel.preview(_ ids: [NodeID], clicked: NodeID?)` — resolves `store.row(id)` + `store.path(of:)`, keeps `.available` ones, then opens.
  - `ScanModel.preview(paths: [String], clicked: String)` — for rows that carry paths (already known previewable).
  - `ScanModel.previewSelection()` — `preview(selection.sorted(), clicked: nil)`.
  - `struct PreviewAction: Equatable`, `@Entry var preview: PreviewAction?`

- [ ] **Step 1:** Implement the model side. Both `preview` entry points end in one private `open(urls:clicked:)` that runs `PreviewRules.panelItems(clicked:candidates:exists:)` in a `@concurrent` helper (`FileManager.default.fileExists(atPath:)` off the main actor), then on the main actor either sets `previewItems` then `previewShown`, or calls `NSSound.beep()` when it returns nil. Guard `store === self.store` after the awaits, like `withPaths` in `ScanModel+Finder.swift`.
- [ ] **Step 2:** In `ContentView`, `import QuickLook` and add `.quickLookPreview($model.previewShown, in: model.previewItems)` on the root (use `@Bindable` for the binding if needed). Publish `.focusedSceneValue(\.preview, canReveal && !model.selection.isEmpty ? PreviewAction(model: model) : nil)`.
- [ ] **Step 3:** In `ScanCommands`, after "Mostra nel Finder": `Button("Anteprima") { preview?() }.keyboardShortcut("y", modifiers: .command).disabled(preview == nil)`. Add catalog key "Anteprima".
- [ ] **Step 4:** Run `xcodegen generate`, the Debug build and the core suite. Expected: build succeeds without warnings, suite passes.
- [ ] **Step 5: Commit**
```bash
git add App/MacSpace/ScanModel+Preview.swift App/MacSpace/ScanModel.swift App/MacSpace/Views/ContentView.swift App/MacSpace/MacSpaceApp.swift App/MacSpace/Resources/Localizable.xcstrings
git commit -m "feat: Quick Look panel and Archivio › Anteprima (⌘Y) on the selection (#52)"
```

### Task 3: "Anteprima" in the menus, the Trash sheet and VoiceOver

**Files:**
- Modify: `App/MacSpace/Views/ItemMenus.swift`, `App/MacSpace/Views/ChartAccessibility.swift`, `App/MacSpace/Views/BiggestListView.swift`, `App/MacSpace/Views/Sunburst/SunburstView.swift`, `App/MacSpace/Views/Treemap/TreemapView.swift`, `App/MacSpace/Views/Sidebar/SuggestionsView.swift`, `App/MacSpace/Views/Sidebar/DuplicatesSection.swift`, `App/MacSpace/Views/Trash/TrashConfirmationSheet.swift`, `App/MacSpace/ScanModel+Trash.swift`, `App/MacSpace/Resources/Localizable.xcstrings`

**Interfaces:**
- Consumes: `ChartMenuTarget.node(_, hasChildren:, preview:)`, `SuggestionItem.preview`, `ArcSegment.kind`/`TreemapTile.kind` (Task 1); `ScanModel.preview(_:clicked:)`, `preview(paths:clicked:)` (Task 2).
- Produces: `PreviewMenuItem(availability: PreviewAvailability, open: () -> Void)` — "Anteprima", or disabled "Anteprima (solo nel cloud)", or nothing for `.hidden`; `TrashCandidate.flags: NodeFlags`; `View.previewAction(_ availability:, _ open:)` (named VO action "Anteprima", only for `.available`).

- [ ] **Step 1:** `NodeContextMenu` gains `preview: PreviewAvailability`; `PreviewMenuItem` goes first in its second group, before "Apri". Its action: `model.preview(targets, clicked: node)` then `acted()`. `ChartContextMenu` passes the target's `preview`; `BiggestRow` passes `PreviewRules.availability(kind: row.kind, flags: row.flags)`.
- [ ] **Step 2:** `SuggestionRowMenu` and `DuplicateRowMenu`: `PreviewMenuItem` first in the second group. Suggestion: `model.preview(paths: <the section's items with preview == .available>.map(\.path), clicked: item.path)`; the menu gets the section's items. Duplicate copy: `.available` always; arrows over the group's copies' paths.
- [ ] **Step 3:** Trash sheet: `TrashCandidate` gains `flags` (from `row.flags` where it is built). `TrashCandidateRow` gets `.contextMenu { PreviewMenuItem(...) }` opening `model.preview(paths: <the sheet's available candidates' paths>, clicked: candidate.path)`, and the VO action. Nothing else in the sheet changes.
- [ ] **Step 4:** VO: `previewAction` on chart elements (from the element's kind and flags), list rows, suggestion rows, duplicate rows, Trash rows. Catalog key "Anteprima (solo nel cloud)".
- [ ] **Step 5:** Debug and Release builds (no warnings), core suite, JSON check of the catalog.
- [ ] **Step 6: Commit**
```bash
git add App/MacSpace/Views/ItemMenus.swift App/MacSpace/Views/ChartAccessibility.swift App/MacSpace/Views/BiggestListView.swift App/MacSpace/Views/Sunburst/SunburstView.swift App/MacSpace/Views/Treemap/TreemapView.swift App/MacSpace/Views/Sidebar/SuggestionsView.swift App/MacSpace/Views/Sidebar/DuplicatesSection.swift App/MacSpace/Views/Trash/TrashConfirmationSheet.swift App/MacSpace/ScanModel+Trash.swift App/MacSpace/Resources/Localizable.xcstrings
git commit -m "feat: Anteprima in the item menus, the Trash sheet and VoiceOver (#52)"
```
- [ ] **Step 7: Owner live check** (Release build, GUI rules): right-click a photo or PDF in the list → Anteprima opens, arrows move; a folder shows no Anteprima; a cloud-only file shows it disabled; ⌘Y on a ⌘-selection; ⌘Y on only folders beeps; Anteprima from a Trash sheet row opens over the sheet, Annulla, nothing moved.
