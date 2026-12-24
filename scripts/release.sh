#!/usr/bin/env bash
# Builds a Release MacSpace.app, signs it ad hoc and zips it for a GitHub release. Run by the release
# workflow (.github/workflows/release.yml); by hand it makes the same zip, to try it.
#
# Ad-hoc signing carries no name or email (an Apple Development certificate would publish the
# developer's Apple ID in every zip). The cost: the app is not notarized, so macOS asks once per
# version to "Open Anyway", and Full Disk Access must be granted again after each update.
#
# Usage: scripts/release.sh            → build/MacSpace.zip, and build/MacSpace.zip.sig with MACSPACE_UPDATE_KEY set
set -euo pipefail

cd "$(dirname "$0")/.."

fail() { echo "error: $*" >&2; exit 1; }

[[ -z "$(git status --porcelain --untracked-files=no)" ]] || fail "uncommitted changes; release from a clean tree"
# XcodeGen compiles everything under these paths, tracked or not.
[[ -z "$(git ls-files --others --exclude-standard -- App MacSpaceCore project.yml)" ]] \
    || fail "untracked files under App/ or MacSpaceCore/ would end up in the release"

setting() { sed -n "s/^ *$1: *\"\{0,1\}\([^\"# ]*\)\"\{0,1\}.*$/\1/p" project.yml | head -1; }
version=$(setting MARKETING_VERSION)
build=$(setting CURRENT_PROJECT_VERSION)
[[ -n "$version" && -n "$build" ]] || fail "MARKETING_VERSION / CURRENT_PROJECT_VERSION not found in project.yml"

echo "MacSpace $version ($build) at $(git rev-parse --short HEAD)"

out=build
# .noindex: Spotlight must not list the built app beside the installed one (#111).
derived="$out/DerivedData.noindex"
rm -rf "$out"
mkdir -p "$out"

xcodegen generate --quiet
xcodebuild -project MacSpace.xcodeproj -scheme MacSpace -configuration Release \
    -destination "platform=macOS" -derivedDataPath "$derived" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    build -quiet

app="$derived/Build/Products/Release/MacSpace.app"
plist="$app/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" == "$version" ]] || fail "built version differs from $version"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")" == "$build" ]] || fail "built build number differs from $build"

verify() {
    codesign --verify --deep --strict "$1"
    local info
    info=$(codesign -dvv "$1" 2>&1)
    grep -q '^Signature=adhoc' <<<"$info" || fail "$1 is not signed ad hoc"
    ! grep -q '^Authority=' <<<"$info" || fail "$1 carries a signing identity"
    grep -q 'flags=.*runtime' <<<"$info" || fail "$1 lacks the hardened runtime"
    ! codesign -d --entitlements - "$1" 2>/dev/null | grep -q 'get-task-allow' || fail "$1 is debuggable (get-task-allow)"
}
verify "$app"

zip="$out/MacSpace.zip"
ditto -c -k --keepParent "$app" "$zip"

check=$(mktemp -d)
trap 'rm -rf "$check"' EXIT
ditto -x -k "$zip" "$check"
verify "$check/MacSpace.app"

echo "ok: $zip (ad hoc, hardened runtime, not debuggable)"
shasum -a 256 "$zip"

# The in-app update (#104) installs only an archive signed with the project's update key, whose
# public half is in the app. The private half comes from MACSPACE_UPDATE_KEY: in the release
# workflow, the repository secret of that name (scripts/update-key.swift).
if [[ -z "${MACSPACE_UPDATE_KEY:-}" ]]; then
    # A release without its signature could never be installed by the copies already out.
    [[ -z "${CI:-}" ]] || fail "MACSPACE_UPDATE_KEY is not set: the release would not be signed"
    echo "warning: MACSPACE_UPDATE_KEY is not set: no signature written (releases are signed by the release workflow)" >&2
else
    public=$(swift scripts/update-key.swift public)
    # The app just built must hold this very key, or no installed copy would accept what it signs.
    # Looked for in the binary itself, not in the source: it is what ships.
    grep -aFq "$public" "$app/Contents/MacOS/MacSpace" \
        || fail "the built app does not hold the public half of MACSPACE_UPDATE_KEY (UpdateInstaller.publicKey)"
    swift scripts/update-key.swift sign "$zip" > "$zip.sig"
    swift scripts/update-key.swift verify "$zip" "$zip.sig" "$public" >/dev/null || fail "the signature just written does not verify"
    echo "ok: $zip.sig (update signature)"
fi
