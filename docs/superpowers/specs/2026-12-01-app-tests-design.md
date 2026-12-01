# App test target: drive ScanModel headless (#90)

## Intent

The owner checks the app's own logic by hand in live checks, because the app has no test
target: decisions live in MacSpaceCore where they can, but the orchestration in `ScanModel`
(scan, refresh, cancel, swap, save; the Trash and duplicates flows) cannot be tested there. The
owner wants those checks automated (chosen 2026-12-01, option "app test target", approach A), so
live checks shrink to what is only visible on screen (labels, icons, VoiceOver, layout).

## Goals

- A hosted app test target, `MacSpaceTests`, Swift Testing, run with `xcodebuild test` from the
  command line, headless in the sense that no test clicks or types: tests call `ScanModel`
  directly on the main actor.
- Tests never touch the owner's data: no read or write of the real snapshot folder
  (`~/Library/Caches/com.massilp.macspace/Snapshots`), the real Trash, or the app's
  `UserDefaults` domain; scans run on throwaway folders the tests create and delete.
- The app, launched as the test host, starts inert: no scan, no snapshot load, no onboarding
  sheet, no defaults written.
- First tests cover existing `ScanModel` behavior end to end (see "First tests").
- `scripts/` gains nothing new unless needed; the command is documented in the README's
  development section (or CLAUDE.md if that is where build commands live).

## Non-goals

- UI tests (XCUITest), screenshots, VoiceOver output.
- Moving the target/volume state out of `ContentView`: that is done in #82's branch (PR #89)
  after this merges, because #89 rewrites the same handlers. Likewise the tests for #81 (PR #87)
  and #80 (PR #88) land in those branches.
- Changing what the app does for the user.

## Anti-goals

- A test run that scans the startup disk, moves a real file to the Trash, or overwrites a saved
  snapshot.
- Seams that change production behavior or cost (the defaults must be today's objects).
- Flaky tests: no sleeps as synchronization; wait on the model's own completion (the task the
  model runs, or an observable state) with a bounded timeout.

## Constraints

- Swift 6 strict concurrency; `ScanModel` is `@MainActor @Observable`.
- XcodeGen (`project.yml`); `Local.xcconfig` supplies signing (gitignored, never committed).
- Release build stays warning-free; core suite unchanged.
- No new dependencies.

## Approaches

1. **Hosted app test target + small dependency seams** (chosen by the owner): tests use
   `@testable import MacSpace`, the seams make the snapshot folder, disk actions and change
   history replaceable, the app detects it is a test host and stays inert.
2. Move the orchestration into MacSpaceCore and keep no app target (the #17 pattern): clean, but a
   large refactor of `ScanModel`, and what stays in the app is still untested.
3. Hosted target without seams: rejected, tests would touch the owner's snapshots and Trash.

## Decisions

- **Seams.** `ScanModel` takes a `Dependencies` value (name left to the builder) holding:
  the snapshot folder (`SnapshotFolder`, default `.standard`), the disk actions (`DiskActions`,
  default `SystemDiskActions()`), a change-history factory used for `refreshStart` and for the
  stores it creates (default `SystemChangeHistory`, with the timeouts used today), and the
  Full Disk Access check (default `FullDiskAccess.isGranted`). `ScanModel()` keeps meaning
  "the real ones". Every use of `SnapshotFolder.standard`, `SystemDiskActions()`,
  `SystemChangeHistory(...)` and `FullDiskAccess.isGranted` inside `ScanModel` and its extensions
  goes through it.
- **Inert test host.** The app recognizes the test host (the `XCTestConfigurationFilePath`
  environment variable, or an explicit launch argument set in the test scheme) and then shows no
  window content that starts work: no `model.open` at launch, no onboarding, no defaults writes.
  The production path is unchanged.
- **Waiting.** Tests await the work a model call started (expose the current task, or an async
  variant of `open`/`fullScan`/`cancel` for tests) rather than polling with sleeps.
- **Fixtures.** Reuse the core test helpers' approach (a folder with files of given sizes); a
  fake `DiskActions` that renames into a "Trash" folder inside the fixture (as core's
  `RecordingDiskActions`); a `SnapshotFolder(url:)` in a temporary folder; `FakeChangeHistory`
  semantics where a test needs a fixed answer, the real history where the test is about it.
- **Where scanned fixtures live** (owner's choice, 2026-12-01, option a). The system temporary
  folder resolves to `/private/var/folders/…`, which the real safety rules classify as protected
  (`/private` is in `SafetyTables.systemPrefixes`), so nothing there can be trashed. Fixtures
  that a test scans and trashes live in a throwaway folder in the owner's home,
  `~/Library/Caches/MacSpaceTests-<random>`, created at the start of each test and deleted at
  the end (also when the test fails). Its name is not the app's bundle ID. The tests apply the
  real safety rules unchanged; no safety seam. Snapshot folders and other non-scanned files may
  stay in the system temporary folder. If the real rules turn out to refuse items there for a
  reason other than the test's own, the builder picks another throwaway folder in the home and
  says so; the trash test asserts the items are allowed before moving them.
- **Refresh proves the incremental path** (my call). The "Analizza" test injects a fake change
  history that names exactly the changed folder and asserts the model took the incremental
  update (only that folder reread), not a full rescan; a fallback to a full scan fails the test.
  This also avoids waiting on real FSEvents latency.
- **Duplicates tests** (my call) land in #80's branch (PR #88) with the other duplicates work,
  once this target exists there; not in #90.

## First tests (existing behavior)

- A folder scan ends with the tree on screen, `phase` done, and a snapshot saved in the test
  snapshot folder (not the real one).
- "Analizza" on a shown scan refreshes incrementally: with the fake history naming the changed
  folder, a file added on disk appears, a file removed disappears, and only that folder was
  reread.
- `cancel()` during a scan leaves no spinner/update state and the previous tree (if any).
- Trash flow (fixture in the home throwaway folder): selecting an item and moving it goes to the
  fake Trash, the tree drops it, the Trash history records it; the real Trash is untouched.
- Opening a target with a saved snapshot shows it first, then refreshes.

## Left to the builder

- Names (`Dependencies`, the test-host flag), where test helpers live, how the scheme passes a
  launch argument, whether the seam is an init parameter or a static set before launch.
- Exact `project.yml` settings for the test bundle (`TEST_HOST`, `BUNDLE_LOADER`, signing from
  `Local.xcconfig`).
