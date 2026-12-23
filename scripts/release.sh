#!/bin/bash
# Builds a release of NetBirdMac: universal (Apple silicon and Intel),
# signed with a Developer ID, notarized by Apple and stapled, then packed
# twice in dist/:
#   NetBirdMac-<v>.zip  what the in-app updater downloads
#   NetBirdMac-<v>.dmg  for first installs (drag to Applications)
# each with a .sha256 beside it.
#
#   scripts/release.sh             build, notarize, package
#   scripts/release.sh --publish   then create GitHub release v<version>
#
# The version is VERSION= in build.sh. Release notes' first paragraph is
# the version commit's summary ("Version 0.2.0: ..."); the updater's prompt
# shows it.
#
# Notarization uses a notarytool keychain profile (NOTARY_PROFILE, default
# appletv-remote-notarization: any app of the same team notarizes with it).
set -euo pipefail

cd "$(dirname "$0")/.."
PUBLISH=""
[ "${1:-}" = "--publish" ] && PUBLISH=1
PROFILE="${NOTARY_PROFILE:-appletv-remote-notarization}"
VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' build.sh)"
[ -n "$VERSION" ] || { echo "no VERSION in build.sh" >&2; exit 1; }
if [ -n "$(git status --porcelain)" ]; then
    echo "the tree has uncommitted changes: a release is built from a commit" >&2
    exit 1
fi
if [ -n "$PUBLISH" ]; then
    # Before the slow part: the release must be new and its commit on GitHub.
    git fetch --quiet --tags origin
    if git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null; then
        echo "v$VERSION is already tagged: bump VERSION in build.sh" >&2
        exit 1
    fi
    if ! git merge-base --is-ancestor HEAD '@{u}'; then
        echo "HEAD isn't pushed: git push first" >&2
        exit 1
    fi
fi

RELEASE=1 SIGN_ID="${SIGN_ID:-Developer ID Application}" ./build.sh

cd dist
APP=NetBirdMac.app
ZIP="NetBirdMac-$VERSION.zip"
DMG="NetBirdMac-$VERSION.dmg"
rm -f "$ZIP" "$ZIP.sha256" "$DMG" "$DMG.sha256"

notarize() {
    echo "notarizing $1 (Apple usually answers within minutes)…"
    # notarytool exits non-zero for a rejected submission too: carry on to
    # read its status and print Apple's reasons.
    local out status id
    out="$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json)" || true
    status="$(printf '%s' "$out" | /usr/bin/python3 -c 'import json,sys
try: print(json.load(sys.stdin).get("status",""))
except Exception: print("")')"
    if [ "$status" != "Accepted" ]; then
        id="$(printf '%s' "$out" | /usr/bin/python3 -c 'import json,sys
try: print(json.load(sys.stdin).get("id",""))
except Exception: print("")')"
        echo "notarization: ${status:-no answer}" >&2
        [ -n "$out" ] && printf '%s\n' "$out" >&2
        [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2
        exit 1
    fi
}

# The app: notarize, staple the ticket in (opens without asking Apple
# first), then zip the stapled app.
ditto -c -k --keepParent "$APP" "$ZIP"
notarize "$ZIP"
xcrun stapler staple "$APP"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
spctl --assess --type execute --verbose "$APP"

# The DMG around the stapled app, with an Applications link to drag onto;
# signed, notarized and stapled itself so it opens cleanly too.
STAGING="$(mktemp -d)/NetBirdMac"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
diskutil image create from --format UDZO --volumeName "NetBirdMac $VERSION" "$STAGING" "$DMG" >/dev/null
rm -rf "$(dirname "$STAGING")"
codesign --force --timestamp --sign "${SIGN_ID:-Developer ID Application}" "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"

shasum -a 256 "$ZIP" > "$ZIP.sha256"
shasum -a 256 "$DMG" > "$DMG.sha256"
echo "ready: dist/$DMG ($(du -h "$DMG" | cut -f1)), dist/$ZIP ($(du -h "$ZIP" | cut -f1)) + .sha256"

if [ -n "$PUBLISH" ]; then
    NEWS="$(git log -1 --format=%s --grep="^Version $VERSION:" | sed "s/^Version $VERSION: *//")"
    gh release create "v$VERSION" "$DMG" "$DMG.sha256" "$ZIP" "$ZIP.sha256" \
        --target "$(git rev-parse HEAD)" \
        --title "NetBirdMac $VERSION" \
        --notes "${NEWS:+New: $NEWS.

}Download NetBirdMac-$VERSION.dmg, open it and drag NetBirdMac to Applications. It's signed with a Developer ID and notarized by Apple; it runs on Apple silicon and Intel Macs with macOS 15 or later, and updates itself from here.

NetBirdMac is a menu bar app for the NetBird daemon: install NetBird itself first (https://docs.netbird.io/get-started/install/macos). Checksums are in the .sha256 files."
fi
