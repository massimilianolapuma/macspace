# macspace

MacSpace is a native macOS disk analyzer: a SwiftUI app (`App/MacSpace`) on top of a UI-free
Swift package, `MacSpaceCore`. Requires macOS 27, Xcode 27 and XcodeGen.

Website: https://massimilianolapuma.github.io/macspace/

## Install

1. Download `MacSpace.zip` from the [latest release](https://github.com/massimilianolapuma/macspace/releases/latest)
   and unzip it; move `MacSpace.app` to Applications.
2. Open it. The app is not notarized by Apple, so macOS blocks it: click «Done» (not «Move to Trash»).
   Then open System Settings › Privacy & Security, scroll to Security and click «Open Anyway» next to
   MacSpace (the button appears only for a while after the blocked attempt). Confirm with your password
   or Touch ID, then click «Open Anyway» once more.
3. Give it Full Disk Access (System Settings › Privacy & Security › Full Disk Access) to see protected
   folders; without it they are marked unreadable.

A version installed by hand repeats steps 2 and 3: the release is signed ad hoc, so macOS treats every
version as a new app. From 0.4.0 MacSpace updates itself (Settings › Updates); then only step 3 is
repeated.

### What MacSpace keeps on your Mac

To open quickly, MacSpace saves the last scan of the startup disk and of the last folder in
`~/Library/Caches/com.massilp.macspace/Snapshots/`. These files hold the names, sizes and dates of
everything scanned, including folders that only Full Disk Access can read (Mail, Messages, Documents…);
they never hold file contents. The folder and its files are readable by your user alone, so other
accounts on the Mac cannot read them. Apps that run as your user can, without Full Disk Access of their
own: such an app can already read most of your files. To remove the saved scans, delete that folder.

### What MacSpace asks the network

At launch, MacSpace asks GitHub which release is the latest
(`api.github.com/repos/massimilianolapuma/macspace/releases/latest`) and tells you when it is newer
than yours. Once GitHub has answered, it does not ask again for a day. The request carries no cookie
and no information about your Mac or your files; GitHub sees what any request shows it, your IP
address. Turn the check off in Settings › Updates; «Check Now» there asks once by hand.

When you choose «Update», MacSpace downloads that release's `MacSpace.zip` and its signature from
GitHub, checks the signature against the project's update key built into the app, unpacks the
archive, checks that it holds MacSpace in the version announced with its code intact, and puts it in
the app's place when you relaunch. An archive that fails any check is discarded. Nothing is
downloaded before you ask, and MacSpace makes no other request.

After an update macOS still wants Full Disk Access granted again: the release is signed ad hoc, so
every version is a new app to macOS (see [#104](https://github.com/massimilianolapuma/macspace/issues/104)).

## Build from source

```sh
cp Local.xcconfig.example Local.xcconfig   # then set DEVELOPMENT_TEAM to your team ID
xcodegen generate                          # creates MacSpace.xcodeproj (not tracked)
open MacSpace.xcodeproj                    # or build from the command line:
xcodebuild -project MacSpace.xcodeproj -scheme MacSpace -configuration Debug build
```

`Local.xcconfig` is untracked; never commit it.

## Tests

The core package:

```sh
cd MacSpaceCore && swift test
```

The app (after `xcodegen generate`):

```sh
xcodebuild test -project MacSpace.xcodeproj -scheme MacSpace -destination 'platform=macOS' -only-testing:MacSpaceTests
```

This launches MacSpace briefly as an inert test host: it opens no window, starts no scan and does not
touch your settings or saved scans.

Opt-in startup-disk benchmark (whole-disk scan; release build; prints files, duration and
peak memory per file):

```sh
cd MacSpaceCore && MACSPACE_BENCH=1 swift test -c release --filter startupDiskScan
```

## Release

A release is a version bump merged to `main`; the rest is automatic.

1. In one pull request:
   - bump `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in `project.yml` (this starts the release and
     names its tag) and the version line in `site/index.html`;
   - in `CHANGELOG.md`, rename `## [Unreleased]` to `## [X.Y.Z] - YYYY-MM-DD` and start an empty
     `## [Unreleased]` above it. That section becomes the release's text.
2. Merge it. `.github/workflows/release.yml` runs on any push to `main` that touches `project.yml`:
   - if release `vX.Y.Z` already exists it stops there;
   - on a macOS 27 / Xcode 27 runner, `scripts/release.sh` builds the Release app, signs it ad hoc (no
     developer identity is embedded), checks it is not debuggable, writes and re-verifies
     `build/MacSpace.zip`, and signs it with the update key (`build/MacSpace.zip.sig`);
   - it creates the tag `vX.Y.Z` and the GitHub release with both files, not as a pre-release (the
     site links to `releases/latest/download/MacSpace.zip`, and installed copies look for both files,
     under exactly these names, in the release tagged `vX.Y.Z`), then redeploys the site.

Run the workflow by hand from the Actions tab to try again a release of the version on `main`.
`scripts/release.sh` on a Mac makes the same zip, unsigned for updates, to try it.

### The update key

Installed copies install only an archive signed with the project's update key (Ed25519). Its public
half is `UpdateInstaller.publicKey` in the app; its private half is the repository secret
`MACSPACE_UPDATE_KEY`, seen only by the signing step of the release workflow.

- A GitHub secret cannot be read back. Whoever makes the key (`swift scripts/update-key.swift generate
  <file>`) keeps a copy of the private half off GitHub, in a password manager.
- Without the key no installed copy can be updated in place: a new key needs a release installed by
  hand. With it, anyone can sign an update that every installed copy accepts.
- The GitHub account and repository names must not change: installed copies ask for releases by name.

## License

MIT, see [LICENSE](LICENSE).
