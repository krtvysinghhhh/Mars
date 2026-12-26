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
BINARIES=("Mars" "mars-core" "mars-extract")

cd "$ROOT"
mkdir -p "$DEST_PARENT"
WORK="$(mktemp -d "$DEST_PARENT/.mars-install.XXXXXX")"
STAGE="$WORK/staged.app"
DEST_PREV_TMP="$WORK/rollback.app"
OLDER="$WORK/older.app"
installing=false
cleanup() {
    # Keep both original bundles until the new copy and rollback are in
    # place. If recovery itself fails, retain the work directory.
    if [ "$installing" = true ] && [ ! -e "$STAGE" ] && [ -e "$DEST" ]; then
        mv "$DEST" "$STAGE"
    fi
    if [ -e "$DEST_PREV_TMP" ] && [ ! -e "$DEST" ]; then
        mv "$DEST_PREV_TMP" "$DEST"
    fi
    if [ -e "$OLDER" ] && [ ! -e "$PREVIOUS" ]; then
        mv "$OLDER" "$PREVIOUS"
    fi
    rm -rf "$STAGE"
    rmdir "$WORK" 2>/dev/null || true
}
trap cleanup EXIT

fail() {
    echo "install.sh: $1" >&2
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
        lipo -verify_arch arm64 "$bundle/Contents/MacOS/$name" || return 1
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
ditto "$APP" "$STAGE"
verify_bundle "$STAGE" || fail "staged application failed integrity checks"
[ "$(checksums "$STAGE")" = "$(checksums "$APP")" ] || fail "staged application checksum mismatch"

# Never terminate a user's session or rotate a bundle out from under it.
[ ! -L "$DEST" ] && [ ! -L "$PREVIOUS" ] || fail "refusing to replace a symbolic link"
running=$(ps -axww -o comm=) || fail "cannot check running applications"
if grep -Fxq "$DEST/Contents/MacOS/Mars" <<<"$running"; then
    fail "quit MARS before installing"
fi
keep_previous=false
if grep -Fxq "$PREVIOUS/Contents/MacOS/Mars" <<<"$running"; then
    # A previous install may already have moved a live copy here. Reuse
    # it only if it is an intact, identical rollback for this update.
    if ! codesign --verify --strict --deep "$PREVIOUS" || ! diff -qr "$DEST" "$PREVIOUS" >/dev/null; then
        fail "quit the running rollback copy before installing"
    fi
    keep_previous=true
fi

if [ -e "$DEST" ]; then
    mv "$DEST" "$DEST_PREV_TMP"
fi

installing=true
mv "$STAGE" "$DEST"
verify_bundle "$DEST" || fail "installed application failed integrity checks"
[ "$(checksums "$DEST")" = "$(checksums "$APP")" ] || fail "installed application checksum mismatch"

# Keep exactly one rollback copy of the previously installed bundle.
if [ -e "$DEST_PREV_TMP" ] && [ "$keep_previous" = false ]; then
    if [ -e "$PREVIOUS" ]; then
        mv "$PREVIOUS" "$OLDER"
    fi
    mv "$DEST_PREV_TMP" "$PREVIOUS"
fi
installing=false
rm -rf "$DEST_PREV_TMP" "$OLDER"

echo "Installed: $DEST"
echo "Rollback copy: $PREVIOUS"
