# Remove Local Copy Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** iCloud items can have their local copy removed (evicted) after a confirmation and a re-check of each item. Third-party cloud items get the documented fallback ("Mostra nel Finder"). Suggestion 4 lists large downloaded cloud files.

**Architecture:**
- **Core.** `DiskActions.evictLocalCopy` and `CloudStatus` sit behind protocols. `FileTree.resize` updates the tree in place. `ScanStore.localCopies` and `evictLocalCopies` mirror `trash`'s re-check-then-act shape. `SuggestionKind.cloudCopies` adds the suggestion.
- **App.** A selection-bar button and a suggestion action open `LocalCopySheet`.

**Tech Stack:** Swift 6, Foundation (`evictUbiquitousItem`, `ubiquitousItemIsUploaded`), SwiftUI, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-11-28-local-copy-design.md`

## Global Constraints

- **The only write is `FileManager.evictUbiquitousItem(at:)`.** It is only for items whose verdict is `.cloudSynced` with owner `SafetyTables.iCloudDriveName`. Never delete, and never move to the Trash here.
- **Per-item re-checks, in order:**
  1. iCloud, else `.notICloud(provider)`;
  2. present with the same inode, else `.gone` or `.changed`;
  3. not open, else `.open`;
  4. every non-dataless file node at or below is uploaded, else `.notUploaded`, or `.unverified` when unknown;
  5. evict, else `.failed(message)`.
- **After a successful evict**, each file node at or below is `stat`ed again and `resize`d. `.dataless` is set when reported.
- **Refusals:** `evictLocalCopies` refuses everything until `scanFinished`, which covers restored snapshots. The app disables it whenever `trashUnavailableReason` is set.
- **The suggestion:** files ≥ 50 000 000 bytes, at most 50, under `~/Library/Mobile Documents`, the synced home folders or `~/Library/CloudStorage`, judged `.cloudSynced`, not dataless.
- **Copy** is exactly as in the spec's App section (Italian, catalog edited by hand).
- **Commits** carry no attribution lines. Never commit `Local.xcconfig`. Leave `docs/macspace-audit.md` and `.impeccable/` alone.

## Review Focus

1. **A file that is still uploading.** It must never be evicted. Test: `evictSkipsNotUploaded`, and `.unverified` for an unknown answer.
2. **A third-party item in a mixed selection.** It is skipped with its provider, the iCloud ones still go, and nothing is written for it. Test: `evictSkipsThirdParty`.
3. **A restored snapshot or an unfinished scan.** Nothing is evicted. Test: `evictRefusedBeforeScanFinished`.
4. **The tree after a folder is evicted.** Every file below shrinks, and the ancestors' sizes, category totals and age totals stay consistent. Test: `resizeMatchesAFreshTree` and `evictUpdatesTheTree`.
5. **A hard-linked duplicate under the folder** (size 0 in the tree). It is not resized below 0 or credited. Test: in `evictUpdatesTheTree`, a duplicate stays at 0.

---

### Task 1: Core: resize, local copies, eviction

**Files:**
- Modify:
  - `MacSpaceCore/Sources/MacSpaceCore/Actions/DiskActions.swift`: `evictLocalCopy`, `CloudStatus`, `SystemCloudStatus`;
  - `MacSpaceCore/Sources/MacSpaceCore/Model/FileTree.swift`: `resize`.
- Create: `MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore+LocalCopy.swift`, with `LocalCopy`, `EvictOutcome`, `EvictSkip`, `localCopies`, `evictLocalCopies`.
- Modify: `Tests/MacSpaceCoreTests/Support/RecordingDiskActions.swift`. `evictLocalCopy` records the path and truncates each regular file below it to 0 bytes.
- Test: `MacSpaceCore/Tests/MacSpaceCoreTests/LocalCopyTests.swift`

**Interfaces:**

```swift
public protocol CloudStatus: Sendable { func isUploaded(_ path: String) -> Bool? }
public struct LocalCopy: Sendable, Equatable { public let node: NodeID; public let name: String; public let path: String
    public let localBytes: UInt64; public let provider: String; public var isICloud: Bool }
public enum EvictSkip: Sendable, Equatable { case notICloud(String), gone, changed, open, notUploaded, unverified, failed(String), scanInProgress }
public struct EvictOutcome: Sendable { public var evicted: [(node: NodeID, name: String, freed: UInt64)]
    public var skipped: [(node: NodeID, name: String, reason: EvictSkip)] }
extension ScanStore {
    public func localCopies(_ ids: Set<NodeID>) -> [LocalCopy]
    public func evictLocalCopies(_ ids: Set<NodeID>, actions: any DiskActions, cloud: any CloudStatus,
                                 openFiles: @Sendable () -> OpenFileSet) -> EvictOutcome
}
```

**Test environment:** iCloud Drive's synced folders are injected through `SafetyEnvironment.system(home:apps:…syncedHomeFolders:)`, or whichever parameter the environment takes; check its init. `CloudStorage` is the fixture's `Library/CloudStorage/OneDrive-X`.

- [ ] **Step 1: Write the failing tests:**
  - `resizeMatchesAFreshTree`;
  - `localCopiesPicksCloudItems`;
  - `evictRemovesTheLocalCopy`: the recorded path, the file truncated, the freed bytes equal to the old size, the root size shrunk;
  - `evictSkipsThirdParty`;
  - `evictSkipsChangedGoneOpen`;
  - `evictSkipsNotUploaded`;
  - `evictRefusedBeforeScanFinished`, also on a restored store;
  - `evictUpdatesTheTree`, a folder with a hard-linked duplicate.
- [ ] **Step 2: Run them and see them fail.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run the full suite.** Expected: all pass.
- [ ] **Step 5: Commit.** Message: `feat(core): remove the local copy of iCloud items, re-checked before each eviction`.

### Task 2: Core: suggestion "Copie locali di file nel cloud"

**Files:**
- Modify: `MacSpaceCore/Sources/MacSpaceCore/Safety/Suggestions.swift` (`case cloudCopies`) and `Scan/ScanStore+Suggestions.swift`.
- Test: add to `MacSpaceCore/Tests/MacSpaceCoreTests/SuggestionsTests.swift`.

- [ ] **Step 1: Write the failing test.** `cloudCopiesSuggestion`:
  - included: a 60 MB file in the synced `Documents`, and a 70 MB file under `CloudStorage/OneDrive-X`;
  - excluded: a 10 MB cloud file, a 60 MB file outside the cloud, and a dataless one;
  - expected: the items sorted by size, with nothing preselected.
- [ ] **Step 2: Run it and see it fail.**
- [ ] **Step 3: Implement.** Walk the cloud roots, collecting files, then sort and cap.
- [ ] **Step 4: Run the full suite.**
- [ ] **Step 5: Commit.** Message: `feat(core): suggestion of large downloaded cloud files`.

### Task 3: App: button, sheet, suggestion action

**Files:**
- Create: `App/MacSpace/Views/LocalCopy/LocalCopySheet.swift`
- Create: `App/MacSpace/ScanModel+LocalCopy.swift`: `localCopies(for:)`, `evictLocalCopies(_:)`, and the pending state.
- Modify:
  - `Views/Sidebar/SidebarView.swift`: the selection bar button;
  - `Views/Sidebar/SuggestionsView.swift`: the action for `.cloudCopies`, and its title and description;
  - `Views/ContentView.swift`: the sheet presentation;
  - `Resources/Localizable.xcstrings`.

**Behaviour:**
1. The model keeps `selectionLocalCopies: [LocalCopy]`, recomputed with the selection (through `changeSelection`'s landing), and `pendingLocalCopy: [NodeID]?`.
2. The sheet:
   - lists the iCloud items, with names, sizes and the total;
   - lists the third-party items, grouped by provider, with the limitation text and a "Mostra nel Finder" button per item;
   - has "Annulla" and "Rimuovi copia locale" buttons, disabled with no iCloud items or while `trashUnavailableReason` is set;
   - after the action, shows "Liberati <X>" and the skipped items with their reasons, then "Fine".
3. After an eviction the model refreshes the views, the selection and the suggestions, as after a trash.

- [ ] **Step 1: Implement.**
- [ ] **Step 2: Build Debug and Release** with no warnings.
- [ ] **Step 3: Live test with the owner.**
  - On a OneDrive file: the sheet shows its provider's line and "Mostra nel Finder" reveals it, with nothing changed on disk.
  - If the owner has iCloud Drive: a test file they create in it is evicted (the cloud icon shows in the Finder), then opened again.
- [ ] **Step 4: Commit.** Message: `feat: remove local copy of cloud items, from the selection and from a suggestion`.
