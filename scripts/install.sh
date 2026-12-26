#!/bin/bash
# Build, verify, and install the latest Mars.app into ~/Applications.
# User data, settings, models, and credentials are never touched: only the
# application bundle is replaced, with a rollback copy kept alongside.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/target/Mars.app"
DEST_PARENT="$HOME/Applications"
DEST="$DEST_PARENT/MARS.app"
PREVIOUS="$DEST_PARENT/.mars-previous.app"
STAGE="$DEST_PARENT/.mars-stage.$$"
BINARIES=("Mars" "mars-core" "mars-extract")
DEST_PREV_TMP=""

cd "$ROOT"
mkdir -p "$DEST_PARENT"

fail() {
    echo "install.sh: $1" >&2
    # Restore the previous bundle when the new one cannot be verified.
    if [ -n "$DEST_PREV_TMP" ] && [ -e "$DEST_PREV_TMP" ]; then
        rm -rf "$DEST"
        mv "$DEST_PREV_TMP" "$DEST" || true
        echo "install.sh: previous application restored." >&2
    fi
    rm -rf "$STAGE"
    exit 1
}

verify_bundle() {
    local bundle="$1"
    [ -d "$bundle/Contents/MacOS" ] || return 1
    plutil -lint "$bundle/Contents/Info.plist" >/dev/null || return 1
    cmp -s "$ROOT/assets/brand/mars-logo-master.png" "$bundle/Contents/Resources/BrandMark.png" || return 1
    local iconset_parent iconset
    mkdir -p "$HOME/Library/Caches" || return 1
    iconset_parent="$(mktemp -d "$HOME/Library/Caches/mars-icon.XXXXXX")" || return 1
    iconset="$iconset_parent/Verified.iconset"
    if ! iconutil -c iconset "$bundle/Contents/Resources/AppIcon.icns" -o "$iconset" >/dev/null 2>&1; then
        rm -rf "$iconset_parent"
        return 1
    fi
    local icon
    for icon in icon_16x16.png icon_16x16@2x.png icon_32x32.png icon_32x32@2x.png \
        icon_128x128.png icon_128x128@2x.png icon_256x256.png icon_256x256@2x.png \
        icon_512x512.png icon_512x512@2x.png; do
        if [ ! -s "$iconset/$icon" ]; then
            rm -rf "$iconset_parent"
            return 1
        fi
    done
    rm -rf "$iconset_parent"
    codesign --verify --strict --deep "$bundle" >/dev/null 2>&1 || return 1
    local name
    for name in "${BINARIES[@]}"; do
        [ -x "$bundle/Contents/MacOS/$name" ] || return 1
        lipo -archs "$bundle/Contents/MacOS/$name" 2>/dev/null | grep -qw arm64 || return 1
    done
    [ "$(uname -m)" = "arm64" ] || return 1
}

checksums() {
    local bundle="$1" name
    for name in "${BINARIES[@]}"; do
        shasum -a 256 "$bundle/Contents/MacOS/$name" | awk '{print $1}'
    done
}

echo "Building and verifying (scripts/mac.sh)..."
sh scripts/mac.sh

[ -d "$APP" ] || fail "built application not found at $APP"
verify_bundle "$APP" || fail "built application failed integrity checks"

echo "Staging $APP ..."
rm -rf "$STAGE"
ditto "$APP" "$STAGE"
verify_bundle "$STAGE" || fail "staged application failed integrity checks"
[ "$(checksums "$STAGE")" = "$(checksums "$APP")" ] || fail "staged application checksum mismatch"

# Gracefully stop a running instance of the installed bundle only.
if pgrep -f "$DEST/Contents/MacOS/Mars" >/dev/null 2>&1; then
    echo "Stopping running MARS instance..."
    pkill -TERM -f "$DEST/Contents/MacOS/Mars" || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -f "$DEST/Contents/MacOS/Mars" >/dev/null 2>&1 || break
        sleep 0.5
    done
    pkill -KILL -f "$DEST/Contents/MacOS/Mars" 2>/dev/null || true
fi

DEST_PREV="$DEST"
DEST_PREV_TMP="$DEST_PARENT/.mars-rollback.$$"
rm -rf "$DEST_PREV_TMP"
if [ -e "$DEST" ]; then
    mv "$DEST" "$DEST_PREV_TMP"
    DEST_PREV="$DEST_PREV_TMP"
else
    DEST_PREV="$DEST_PREV_TMP"
fi
trap 'if [ -e "$DEST_PREV_TMP" ] && [ ! -e "$DEST" ]; then mv "$DEST_PREV_TMP" "$DEST"; fi; rm -rf "$STAGE" "$DEST_PREV_TMP"' EXIT

mv "$STAGE" "$DEST"
verify_bundle "$DEST" || fail "installed application failed integrity checks"
[ "$(checksums "$DEST")" = "$(checksums "$APP")" ] || fail "installed application checksum mismatch"

# Keep exactly one rollback copy of the previously installed bundle.
if [ -e "$DEST_PREV_TMP" ]; then
    rm -rf "$PREVIOUS"
    mv "$DEST_PREV_TMP" "$PREVIOUS"
fi
trap - EXIT
rm -rf "$STAGE" "$DEST_PREV_TMP"

echo "Installed: $DEST"
echo "Rollback copy: $PREVIOUS"
