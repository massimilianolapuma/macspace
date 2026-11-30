# Local copy in the item menu Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** "Rimuovi solo la copia locale…" in the chart and list item menus, only on items it can act on.

**Architecture:** The store marks which returned items hold a removable local copy (snapshot and list pages carry a `Set<NodeID>`), caching the iCloud answer per node until verdicts drop; the model merges those sets like verdicts and tracks whether the selection holds one; the menu and VoiceOver read them synchronously.

**Tech Stack:** Swift 6 strict concurrency, SwiftUI, MacSpaceCore with Swift Testing, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-11-30-local-copy-menu-design.md`

## Global Constraints

- Copy: menu "Rimuovi solo la copia locale…" (existing key), VO action "Rimuovi solo la copia locale" (new key). Catalog by hand, alphabetical; validate with `python3 json.load`.
- Core tests: `cd MacSpaceCore && swift test --skip classifierIsAllocationLight --skip readerKeepsAccessTime`. App: Release build without warnings; `xcodegen generate` after adding files.
- No change to the sheet, eviction or suggestions.

## Review Focus

1. An item evicted from the sheet: after the eviction its bit must go (it is now dataless) — the tree changes, verdicts drop, the cache drops (Task 1 test).
2. An item that iCloud does not hold (`isUbiquitous` false) inside a synced folder: never marked (Task 1 test).
3. The expanded list (#55) past row 20: rows carry the bit through `ChildPage` (Task 1 test).
4. Selection with the clicked item not cloud but another selected one is: the item shows and acts on the selection (Task 2, live).
5. A refresh during a scan must not ask iCloud again for items already asked (Task 1 test counts calls).

---

### Task 1: The store marks items with a local copy

**Files:**
- Modify: `MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore+LocalCopy.swift`, `ScanStore.swift` (Snapshot, ChildPage, cache storage), `ScanStore+Safety.swift` (drop the cache with verdicts)
- Test: `MacSpaceCore/Tests/MacSpaceCoreTests/LocalCopyTests.swift`

**Interfaces:**
- Produces: `Snapshot.localCopies: Set<NodeID>` (among segments, tiles, biggest), `ChildPage.localCopies: Set<NodeID>` (among its rows), internal `ScanStore.hasLocalCopy(_ id: NodeID) -> Bool` (same rule as `localCopies`, `isUbiquitous` cached per node).

- [ ] **Step 1: Failing tests** in `LocalCopyTests.swift`:
  - `snapshotMarksLocalCopies`: in `cloudFixture`, snapshot of `Documents` → `localCopies` contains `big.bin` and `folder`; snapshot of `other` → empty.
  - `pagesMarkLocalCopies`: `childPage(of: Documents, offset: 0, limit: 10).localCopies` == same two.
  - `notHeldByICloudIsNotMarked`: `notInICloud: [Documents/big.bin]` → not marked, `folder` still is.
  - `evictedItemLosesItsMark`: evict `big.bin` (all uploaded) → next snapshot does not mark it.
  - `ubiquityIsAskedOncePerNode`: an environment whose `isUbiquitous` counts calls; two snapshots of `Documents` → calls equal the number of iCloud items marked once (no second round); after `invalidateVerdicts()` they are asked again.
- [ ] **Step 2:** Run; expected: build errors (missing fields).
- [ ] **Step 3: Implement.** `hasLocalCopy` shares `localCopies`' checks (extract the non-ubiquity part); cache `[NodeID: Bool]` cleared where `verdictEpoch` is bumped.
- [ ] **Step 4:** Run the core suite; all pass.
- [ ] **Step 5: Commit** `feat(core): mark items with a removable local copy in snapshots and list pages (#54)`.

### Task 2: The menu, the selection and VoiceOver

**Files:**
- Modify: `App/MacSpace/ScanModel.swift` (`localCopyIDs`, merge on apply, `selectionHasLocalCopies`), `App/MacSpace/ScanModel+List.swift` (merge page sets, reset), `App/MacSpace/ScanModel+LocalCopy.swift` (selection recompute after eviction), `App/MacSpace/Views/ItemMenus.swift` (`NodeContextMenu`), `App/MacSpace/Views/Sidebar/SidebarView.swift` (bar reads the model), `App/MacSpace/Views/ChartAccessibility.swift`, `SunburstView.swift`, `TreemapView.swift`, `BiggestListView.swift`, catalog.

**Interfaces:**
- Consumes: `Snapshot.localCopies`, `ChildPage.localCopies`.
- Produces: `ScanModel.localCopyIDs: Set<NodeID>`, `ScanModel.selectionHasLocalCopies: Bool`, `ScanModel.canRemoveLocalCopy(of node: NodeID) -> Bool` (single → `localCopyIDs.contains`, selected with others → `selectionHasLocalCopies`).

- [ ] **Step 1:** Model state and merging (snapshot ∪ list pages, reset with the list and on a new store); `selectionHasLocalCopies` recomputed (latest wins) when `selection` changes and after `evictLocalCopies`.
- [ ] **Step 2:** `NodeContextMenu`: after "Sposta nel Cestino…", `if model.canRemoveLocalCopy(of: node)` → "Rimuovi solo la copia locale…" calling `requestLocalCopy(targets)`, disabled while `trashUnavailableReason != nil`. Selection bar uses `selectionHasLocalCopies`.
- [ ] **Step 3:** VoiceOver: `localCopyAction` on segments, tiles and rows where `canRemoveLocalCopy`; catalog key.
- [ ] **Step 4:** Release build without warnings, core suite, catalog check.
- [ ] **Step 5: Commit** `feat: Rimuovi solo la copia locale in the item menus (#54)`.
- [ ] **Step 6: Owner live check** (iCloud Drive folder with a downloaded file and a cloud-only one; a selection mixing a plain and an iCloud file; VoiceOver actions).
