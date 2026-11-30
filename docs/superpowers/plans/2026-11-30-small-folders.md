# Reaching small folders Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** "Mostra tutti (N)" expands the largest-items list to every child (paged), and a click on "altri" in either chart brings the list to the items it stands for.

**Architecture:** The store serves pages of a folder's children in `children(of:)` order, sorting once per folder state and caching it; the model keeps the expanded folder, the loaded rows and the index where "altri" starts; the list renders lazily and asks for the next page near its end. A click on "altri" maps to "expand + scroll to index k" where k is the number of siblings the chart drew.

**Tech Stack:** Swift 6 strict concurrency, SwiftUI, MacSpaceCore with Swift Testing, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-11-30-small-folders-design.md`

## Global Constraints

- Copy: "Mostra tutti (%lld)", "Mostra meno" (existing key), VO action "Mostra tutti". Catalog `App/MacSpace/Resources/Localizable.xcstrings` by hand, alphabetical; validate with `python3 json.load`.
- Core tests: `cd MacSpaceCore && swift test --skip classifierIsAllocationLight --skip readerKeepsAccessTime`. App: `xcodebuild -project MacSpace.xcodeproj -scheme MacSpace -configuration Debug build -quiet`; `xcodegen generate` after adding files.
- Page size 500. No change to the charts' layout or the Trash path.
- Expanded state lives while the center stays the same folder; reset on any center change.

## Review Focus

1. A refresh (or a rescan that keeps the folder) while expanded and scrolled deep: rows reload, the scroll position and expansion stay, no duplicate or missing rows — `childPageAfterChangeReflectsIt` (Task 1) pins the cache invalidation; the rest is the live check.
2. A page arriving after the center changed or the store was replaced must be dropped — guard in Task 2.
3. A folder of 1,000,000 children: expand and scroll without a stall — measured in Task 2 (Release, synthetic tree via a core perf test).
4. Treemap "altri" built from the tile budget (`maxTilesPerFamily`) with equal-size siblings: the drawn ones must be the first k of `children(of:)` (ties by name) — `treemapDrawnSiblingsArePrefixOfChildren` (Task 1).
5. A click on a deep "altri" whose parent then refreshes before the list loads: the list must scroll to the merged items of that parent, not of the old center — Task 3 guards on the center after `drill`.

---

### Task 1: Store pages and the "altri" prefix rule

**Files:**
- Modify: `MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore.swift`
- Create: `MacSpaceCore/Tests/MacSpaceCoreTests/ChildPageTests.swift`
- Modify (only if the tie test fails): `MacSpaceCore/Sources/MacSpaceCore/Layout/TreemapLayout.swift`

**Interfaces:**
- Produces:
  - `public struct ChildPage: Sendable { public let rows: [NodeRow]; public let verdicts: [NodeID: SafetyVerdict]; public let total: Int }`
  - `ScanStore.childPage(of folder: NodeID, offset: Int, limit: Int) -> ChildPage` — rows `offset..<offset+limit` of `children(of: folder)` order, stamped, with verdicts; `total` = child count; empty rows and total 0 for an unknown id.
  - `ScanStore.childCount(of folder: NodeID) -> Int`

- [ ] **Step 1: Failing tests** in `ChildPageTests.swift`:
  - `childPageFollowsChildrenOrder`: a folder with 1,203 files of distinct sizes → pages `(0,500)`, `(500,500)`, `(1000,500)` concatenated equal `tree children(of:)` order (compare names), last page has 203 rows, `total == 1203` on each.
  - `childPageFirstRowsMatchBiggest`: `childPage(of:, offset: 0, limit: 20).rows.map(\.id) == rows(childrenOf:, limit: 20).map(\.id)`.
  - `childPageCarriesVerdicts`: every row id has a verdict and `row.safety == verdicts[id]!.level`.
  - `childPageOutOfRangeIsEmpty`: offset 5000 on 1,203 → no rows, total 1203; unknown id → no rows, total 0.
  - `childPageAfterChangeReflectsIt`: take page 0, insert one larger file into the folder (`store.insert`), take page 0 again → the new file is first and `total` grew by 1.
  - `sunburstDrawnSiblingsArePrefixOfChildren` and `treemapDrawnSiblingsArePrefixOfChildren`: a folder with 1 big file and 2,000 one-byte files (equal sizes, distinct names) → the node siblings drawn under the center (non-"altri" elements with `parent == center`) equal the first k ids of `children(of: center)`, and an "altri" element exists.
- [ ] **Step 2:** Run the core tests. Expected: build errors (missing `childPage`, `ChildPage`, `childCount`).
- [ ] **Step 3: Implement.** Cache one folder's sorted children (`[NodeID]`) keyed by `(folder, tree.count, tree.size(folder))` (any insert changes the count; any trash, eviction or size change below changes the folder's size); rebuild with `children(of:)` on a miss. Verdicts with `judged(id)` as `snapshot` does. If the treemap tie test fails, make the family's kept tiles break ties like `children(of:)` (name) and ledger it.
- [ ] **Step 4:** Run the core tests. Expected: all pass.
- [ ] **Step 5: Commit** `feat(core): pages of a folder's children, in list order (#55)`.

### Task 2: "Mostra tutti" in the list, paged

**Files:**
- Create: `App/MacSpace/ScanModel+List.swift`
- Modify: `App/MacSpace/ScanModel.swift` (state, reset on center change, reload on refresh), `App/MacSpace/Views/BiggestListView.swift`, catalog
- Test: `MacSpaceCore/Tests/MacSpaceCoreTests/ChildPageTests.swift` (perf)

**Interfaces:**
- Consumes: `childPage(of:offset:limit:)`, `childCount(of:)` (Task 1).
- Produces:
  - `ScanModel.biggestTotal: Int` (child count of the center, from the snapshot path)
  - `ScanModel.listExpanded: Bool`, `ScanModel.allRows: [NodeRow]`, `ScanModel.mergedFrom: Int?`
  - `ScanModel.expandList(scrollTo index: Int? = nil)`, `collapseList()`, `loadMoreRows()`

- [ ] **Step 1:** Perf test `childPageMillionChildren` (skipped unless `MACSPACE_PERF=1`, like other perf tests if any; else plain): 1,000,000 files under one folder → first `childPage(offset: 0, limit: 500)` under 1 s in debug, second page under 50 ms (cache hit). Run, record numbers in the ledger.
- [ ] **Step 2:** Model: the center's child count comes with each refresh (`childCount(of: center)`); `expandList` loads page 0 (500), sets `listExpanded`; `loadMoreRows` appends the next page when `allRows.count < biggestTotal`; each page request captures `(store, center)` and is dropped if either changed. Center change (drill, goUp, breadcrumb, reveal, new store) resets `listExpanded`, `allRows`, `mergedFrom`. A refresh of the same center while expanded reloads `0..<allRows.count` in pages and replaces `allRows` once.
- [ ] **Step 3:** View: rows come from `allRows` when expanded, else `biggest`; `LazyVStack`; the last row's `onAppear` calls `loadMoreRows()`; foot button "Mostra tutti (\(biggestTotal))" when `biggestTotal > ScanModel.biggestLimit` and not expanded, "Mostra meno" when expanded (collapsing scrolls to top). Rows past 20 use the same `BiggestRow`. Add catalog key "Mostra tutti (%lld)".
- [ ] **Step 4:** Debug build and core suite. Expected: build without warnings, suite passes.
- [ ] **Step 5: Commit** `feat: Mostra tutti in the largest-items list, loaded in pages (#55)`.

### Task 3: A click on "altri"

**Files:**
- Modify: `App/MacSpace/Views/Sunburst/SunburstPointerLayer.swift`, `App/MacSpace/Views/Treemap/TreemapPointerLayer.swift`, `App/MacSpace/Views/ChartAccessibility.swift`, `App/MacSpace/Views/Sunburst/SunburstView.swift`, `App/MacSpace/Views/Treemap/TreemapView.swift`, `App/MacSpace/ScanModel+List.swift`, `App/MacSpace/Views/BiggestListView.swift`, `App/MacSpace/Views/ContentView.swift`, catalog

**Interfaces:**
- Consumes: `expandList(scrollTo:)`, `mergedFrom` (Task 2).
- Produces: `ScanModel.showMerged(parent: NodeID, drawnSiblings: Int)`; `ScanModel.inspectorRequest: Int` (bumped to ask the window to show the inspector on "Elementi").

- [ ] **Step 1:** `showMerged`: if `parent != center`, `drill(into: parent)` and wait for that refresh (guard the center is still `parent` after it); then `expandList(scrollTo: drawnSiblings)`, set `mergedFrom = drawnSiblings` and clear it after the suggestion outline's duration; bump `inspectorRequest`. `drawnSiblings` = count of node elements with `parent == thatParent` in the current segments/tiles.
- [ ] **Step 2:** Pointer layers: a click on an "altri" element (node nil, not ⌘/control) calls `showMerged`; link pointer over "altri". VO: default action "Mostra tutti" on merged elements (`ChartAccessibility`). ContentView: on `inspectorRequest` change, show the inspector and select the "Elementi" tab.
- [ ] **Step 3:** List: scroll to `mergedFrom` (ScrollViewReader by row id once that row is loaded; load pages until it is), outline rows with index ≥ `mergedFrom` (the suggestion outline style).
- [ ] **Step 4:** Debug and Release builds, core suite, catalog JSON check.
- [ ] **Step 5: Commit** `feat: a click on altri shows its items in the list (#55)`.
- [ ] **Step 6: Owner live check:** Library → "Mostra tutti" shows Mobile Documents; a deep "altri" click opens its folder and scrolls; a cache folder with many files expands and scrolls smoothly; refresh while expanded keeps the place; inspector hidden → click on "altri" shows it.
