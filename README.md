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

Each new version repeats steps 2 and 3: the release is signed ad hoc, so macOS treats every version as
a new app.

### What MacSpace keeps on your Mac

To open quickly, MacSpace saves the last scan of the startup disk and of the last folder in
`~/Library/Caches/com.massilp.macspace/Snapshots/`. These files hold the names, sizes and dates of
everything scanned, including folders that only Full Disk Access can read (Mail, Messages, Documents…);
they never hold file contents. The folder and its files are readable by your user alone, so other
accounts on the Mac cannot read them. Apps that run as your user can, without Full Disk Access of their
own: such an app can already read most of your files. To remove the saved scans, delete that folder.

### What MacSpace asks the network

At launch, at most once a day, MacSpace asks GitHub which release is the latest
(`api.github.com/repos/massimilianolapuma/macspace/releases/latest`) and tells you when it is newer
than yours. The request carries no cookie and nothing about your Mac or your files; GitHub sees what
any request shows it, your IP address. Turn the check off in Settings › Updates; «Check Now» there asks
once by hand. MacSpace makes no other request, and it downloads and installs nothing by itself: a new
version is installed by hand, like the first.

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

1. Bump `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in `project.yml` and the version line in
   `site/index.html`.
2. Tag the commit `vX.Y.Z` and run `scripts/release.sh`. It builds the Release app, signs it ad hoc
   (no developer identity is embedded), checks it is not debuggable, and writes and re-verifies
   `build/MacSpace.zip`.
3. `gh release create vX.Y.Z build/MacSpace.zip`, not as a pre-release: the site links to
   `releases/latest/download/MacSpace.zip`.

## License

MIT, see [LICENSE](LICENSE).
