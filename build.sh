#!/bin/bash
# Builds NetBirdMac.app, signs it, installs it to ~/Applications and
# relaunches it if it was running.
#
#   ./build.sh              build + install
#   SIGN_ID=- ./build.sh    ad-hoc signature
#   RELEASE=1 ./build.sh    a release: universal (Apple silicon and Intel),
#                           secure timestamps for notarization, written to
#                           dist/NetBirdMac.app instead of installed
#                           (scripts/release.sh notarizes and packages it)
set -euo pipefail
cd "$(dirname "$0")"

BUNDLE_ID="${BUNDLE_ID:-io.github.alokdhir.netbird.NetBirdMac}"
NAME="NetBirdMac"
DEST="${DEST:-$HOME/Applications/$NAME.app}"
VERSION="1.0.1"
BUILD="$(date +%Y%m%d.%H%M%S)"
if [ -z "${SIGN_ID:-}" ]; then
    # Not grep -q: it exits at the first match, and pipefail then reports security's SIGPIPE.
    if security find-identity -v -p codesigning | grep '"Developer ID Application' >/dev/null; then
        SIGN_ID="Developer ID Application"
    else
        SIGN_ID="Apple Development"
    fi
fi

RELEASE="${RELEASE:-}"
if [ -n "$RELEASE" ]; then
    TIMESTAMP=(--timestamp)  # notarization needs a secure timestamp
    SWIFT_ARCH=(--arch arm64 --arch x86_64)
else
    TIMESTAMP=(--timestamp=none)
    SWIFT_ARCH=()
fi
swift build -c release --quiet --product NetBirdMac ${SWIFT_ARCH[@]+"${SWIFT_ARCH[@]}"}
BIN="$(swift build -c release ${SWIFT_ARCH[@]+"${SWIFT_ARCH[@]}"} --show-bin-path)/NetBirdMac"

STAGE="$(mktemp -d)/$NAME.app"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp "$BIN" "$STAGE/Contents/MacOS/$NAME"
strip -x "$STAGE/Contents/MacOS/$NAME"
cp Sources/NetBirdMac/Resources/* "$STAGE/Contents/Resources/"
cp Sources/NetBirdCore/Generated/LICENSE-NetBird "$STAGE/Contents/Resources/"
# Asset-catalog app icon (System Settings ignores a bare .icns); AppIcon.icns stays as fallback.
xcrun actool Sources/NetBirdMac/Assets.xcassets --compile "$STAGE/Contents/Resources" \
  --platform macosx --minimum-deployment-target 15.0 --app-icon AppIcon \
  --output-partial-info-plist "$(dirname "$STAGE")/assets.plist" >/dev/null
cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>NetBirdMacRelease</key><$( [ -n "$RELEASE" ] && echo true || echo false )/>
  <key>NSHumanReadableCopyright</key><string>© 2026 Alok Dhir, MIT. Unofficial client for the NetBird daemon; NetBird icons and daemon API © NetBird GmbH, BSD-3-Clause.</string>
</dict>
</plist>
PLIST
codesign --force --options runtime "${TIMESTAMP[@]}" --sign "$SIGN_ID" --identifier "$BUNDLE_ID" "$STAGE"

if [ -n "$RELEASE" ]; then
    OUT="$(pwd)/dist"
    mkdir -p "$OUT"
    rm -rf "$OUT/$NAME.app"
    mv "$STAGE" "$OUT/$NAME.app"
    echo "built $OUT/$NAME.app ($VERSION build $BUILD, $(lipo -archs "$OUT/$NAME.app/Contents/MacOS/$NAME"), signed: $SIGN_ID)"
    exit 0
fi

running=0
if pgrep -qx "$NAME"; then
    running=1
    osascript -e 'quit app id "'"$BUNDLE_ID"'"' 2>/dev/null || pkill -x "$NAME" || true
    # `open` on a bundle whose old instance is still exiting would only
    # activate that one; wait for it to be gone.
    for _ in $(seq 1 50); do pgrep -qx "$NAME" || break; sleep 0.1; done
    pkill -9 -x "$NAME" 2>/dev/null || true
fi
mkdir -p "$(dirname "$DEST")"
rm -rf "$DEST"
mv "$STAGE" "$DEST"
echo "installed $DEST ($VERSION build $BUILD, $(stat -f %z "$DEST/Contents/MacOS/$NAME") bytes, signed: $SIGN_ID)"
[ "$running" = 1 ] && open "$DEST"
exit 0
