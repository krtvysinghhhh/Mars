#!/bin/bash
# Build, verify, and install the latest Mars.app into ~/Applications.
# User data, settings, models, and credentials are never touched: only the
# application bundle is replaced. Keep backups out of application discovery.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/target/Mars.app"
DEST_PARENT="$HOME/Applications"
DEST="$DEST_PARENT/Mars.app"
LEGACY="$DEST_PARENT/.mars-previous.app"
BACKUPS="$HOME/Library/Application Support/Mars/Backups.noindex"
PREVIOUS="$BACKUPS/Mars.app"
LSREGISTER="${MARS_LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}"
BINARIES=("Mars" "mars-core" "mars-extract")

cd "$ROOT"
mkdir -p "$DEST_PARENT" "$BACKUPS"
if [ -n "${MARS_BUILD_DIR:-}" ]; then
    # Keep the build output separate from the live application and backups.
    build_dir="$(cd "$MARS_BUILD_DIR" && pwd -P)"
    live_dir="$(cd "$DEST_PARENT" && pwd -P)"
    backup_dir="$(cd "$BACKUPS" && pwd -P)"
    case "$build_dir/" in
        "$live_dir/"*|"$backup_dir/"*)
            echo "install.sh: build directory must be outside installation and rollback locations" >&2
            exit 1 ;;
    esac
    APP="$build_dir/Mars.app"
fi
WORK="$(mktemp -d "$BACKUPS/.mars-install.XXXXXX")"
STAGE="$WORK/staged.app"
DEST_PREV_TMP="$WORK/rollback.app"
OLDER="$WORK/older.app"
COPY="$WORK/copy/Mars.app"
original=""
register_original=false
installing=false
cleanup() {
    # Keep both original bundles until the new copy and rollback are in
    # place. If recovery itself fails, retain the work directory.
    if [ "$installing" = true ] && [ ! -e "$STAGE" ] && [ -e "$DEST" ]; then
        "$LSREGISTER" -u "$DEST" || true
        mv "$DEST" "$STAGE"
    fi
    if [ -e "$DEST_PREV_TMP" ] && [ ! -e "$original" ]; then
        mv "$DEST_PREV_TMP" "$original"
    fi
    if [ "$register_original" = true ] && [ -d "$original" ]; then
        "$LSREGISTER" -f "$original" || true
    fi
    if [ -e "$OLDER" ] && [ ! -e "$PREVIOUS" ]; then
        mv "$OLDER" "$PREVIOUS"
    fi
    rm -rf "$STAGE" "$WORK/copy"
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
    local key
    for key in CFBundleName CFBundleDisplayName CFBundleExecutable; do
        [ "$(plutil -extract "$key" raw "$bundle/Contents/Info.plist")" = Mars ] || return 1
    done
    [ "$(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist")" = dev.mars.workspace ] || return 1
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
        case "$(lipo -archs "$bundle/Contents/MacOS/$name" 2>/dev/null)" in *arm64*) ;; *) return 1 ;; esac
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

# Enumerate actual spellings: on default APFS an existence check alone
# cannot distinguish the old MARS.app from Mars.app.
for path in "$DEST_PARENT"/[Mm][Aa][Rr][Ss].app; do
    [ -e "$path" ] || [ -L "$path" ] || continue
    [ -z "$original" ] || fail "multiple Mars installations in $DEST_PARENT"
    original="$path"
done
for path in "$original" "$PREVIOUS" "$LEGACY"; do
    [ ! -L "$path" ] || fail "refusing to replace a symbolic link"
    [ -e "$path" ] || continue
    [ "$(plutil -extract CFBundleIdentifier raw "$path/Contents/Info.plist")" = dev.mars.workspace ] ||
        fail "refusing to replace an unrelated application: $path"
done
[ -x "$LSREGISTER" ] || fail "LaunchServices registration unavailable"
running=$(ps -axww -o comm=) || fail "cannot check running applications"
if grep -Fxiq "$DEST/Contents/MacOS/Mars" <<<"$running" ||
    grep -Fxiq "$original/Contents/MacOS/Mars" <<<"$running" ||
    grep -Fxiq "$PREVIOUS/Contents/MacOS/Mars" <<<"$running"; then
    fail "quit Mars before installing"
fi
if [ -n "$original" ]; then
    # An unset build variable must not downgrade a signed installation.
    if codesign -dv "$original" 2>&1 | grep '^Authority=' >/dev/null; then
        requirement=$(codesign -d -r- "$original" 2>&1 | sed -n 's/^designated => //p')
        if [ -z "$requirement" ] || ! codesign --verify -R="$requirement" "$STAGE"; then
            fail "signing requirement changed; set MARS_SIGN_IDENTITY to the original identity"
        fi
    fi
    # Copy rather than move into the backup path: Dock bookmarks must
    # never follow the original bundle's file ID into the rollback.
    mkdir "$WORK/copy"
    ditto "$original" "$COPY"
    codesign --verify --strict --deep "$COPY" || fail "rollback signature invalid"
    diff -qr "$original" "$COPY" >/dev/null || fail "rollback copy mismatch"
    register_original=true
    "$LSREGISTER" -u "$original" || true
    mv "$original" "$DEST_PREV_TMP"
fi

installing=true
mv "$STAGE" "$DEST"
verify_bundle "$DEST" || fail "installed application failed integrity checks"
[ "$(checksums "$DEST")" = "$(checksums "$APP")" ] || fail "installed application checksum mismatch"

if [ -d "$LEGACY" ]; then
    "$LSREGISTER" -u "$LEGACY" || true
fi
"$LSREGISTER" -f "$DEST" || fail "cannot register Mars"
if [ -d "$COPY" ]; then
    if [ -e "$PREVIOUS" ]; then
        mv "$PREVIOUS" "$OLDER"
    fi
    mv "$COPY" "$PREVIOUS"
fi
installing=false
register_original=false
rm -rf "$DEST_PREV_TMP" "$OLDER"

# Never rename the executable bundle of a live pre-migration session.
if [ -d "$LEGACY" ]; then
    if grep -Fxiq "$LEGACY/Contents/MacOS/Mars" <<<"$running"; then
        echo "Live legacy session preserved; migrate its bundle after quitting Mars."
    elif [ ! -e "$BACKUPS/Legacy" ]; then
        mkdir "$BACKUPS/Legacy"
        mv "$LEGACY" "$BACKUPS/Legacy/Mars.app"
    fi
fi

echo "Installed: $DEST"
if [ -d "$PREVIOUS" ]; then echo "Rollback copy: $PREVIOUS"; fi
