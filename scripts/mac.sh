#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
test "$(uname -s)" = Darwin
xcrun swiftc -typecheck scripts/liveprovider.swift
logo=assets/brand/mars-logo-master.png
test -s "$logo"
dimensions=$(sips -g pixelWidth -g pixelHeight "$logo" | awk '/pixelWidth/ {w=$2} /pixelHeight/ {h=$2} END {print w, h}')
read -r width height <<EOF
$dimensions
EOF
test "$width" -eq "$height"
test "$width" -ge 1024
cargo build --release --locked
# A checkout in a file-provider folder may continuously acquire FinderInfo.
# Allow a caller to choose an existing, local build directory instead.
output_dir=${MARS_BUILD_DIR:-"$PWD/target"}
test -d "$output_dir"
output_dir=$(cd "$output_dir" && pwd -P)
destination="$output_dir/Mars.app"
test ! -L "$destination"
if [ -e "$destination" ]; then
    test -d "$destination"
    test "$(plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist")" = dev.mars.workspace
fi
# Build outside the repository's file-provider directories: they can attach
# FinderInfo to new .app bundles while the compiler is still running.
stage=$(mktemp -d "${TMPDIR:-/tmp}/mars-native.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Mars.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -O macos/extract.swift -o target/release/mars-extract
cp -X target/release/mars-core target/release/mars-extract "$app/Contents/MacOS/"
# Use the exact master artwork in the app UI and derive every icon size from it.
cp -X "$logo" "$app/Contents/Resources/BrandMark.png"
target/release/mars-core providers > target/release/Providers.json
cp -X target/release/Providers.json "$app/Contents/Resources/"
# Always generate a clean iconset. @2x filenames encode points, not pixels.
iconset="$stage/AppIcon.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
  double=$((size * 2))
  sips -z "$size" "$size" "$logo" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z "$double" "$double" "$logo" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
xcrun swift scripts/iconarchive.swift "$iconset" "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Mars</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>dev.mars.workspace</string>
<key>CFBundleName</key><string>Mars</string>
<key>CFBundleDisplayName</key><string>Mars</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>__MARS_VERSION__</string>
<key>CFBundleVersion</key><string>__MARS_BUILD_NUMBER__</string>
<key>MarsSourceCommit</key><string>__MARS_SOURCE_COMMIT__</string>
<key>MarsBuildChannel</key><string>__MARS_BUILD_CHANNEL__</string>
<key>NSMicrophoneUsageDescription</key><string>Record your voice when you choose Record to dictate a draft.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Transcribe your voice on this Mac for review before inserting text into a draft.</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>SUFeedURL</key><string>__MARS_FEED_URL__</string>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLSchemes</key><array><string>dev.mars.workspace.auth</string></array></dict></array>
</dict></plist>
PLIST
# Optional owner-configured first-party HTTPS service; never a client secret.
if [ -n "${MARS_ACCOUNT_ORIGIN:-}" ]; then
    plutil -insert MarsAccountOrigin -string "$MARS_ACCOUNT_ORIGIN" "$app/Contents/Info.plist"
fi
if [ -n "${MARS_SPARKLE_PUBLIC_KEY:-}" ]; then
    plutil -insert SUPublicEDKey -string "$MARS_SPARKLE_PUBLIC_KEY" "$app/Contents/Info.plist"
fi
sparkle_flags=""
if [ -n "${MARS_SPARKLE_FRAMEWORK:-}" ] && [ -d "${MARS_SPARKLE_FRAMEWORK}/Sparkle.framework" ]; then
    mkdir -p "$app/Contents/Frameworks"
    cp -RX "${MARS_SPARKLE_FRAMEWORK}/Sparkle.framework" "$app/Contents/Frameworks/"
    sparkle_flags="-F ${MARS_SPARKLE_FRAMEWORK} -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks"
fi
# shellcheck disable=SC2086
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -parse-as-library -O $sparkle_flags macos/mars.swift macos/Features/*.swift -o "$app/Contents/MacOS/Mars"
mars_version=$(grep -m1 '^version' Cargo.toml | cut -d'"' -f2)
source_commit=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
build_number=$(git rev-list --count HEAD 2>/dev/null || echo 300)
build_channel=${MARS_BUILD_CHANNEL:-$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo development)}
feed_url=${MARS_UPDATE_FEED_URL:-https://marsbykrtvysingh.web.app/appcast.xml}
sed -i '' \
  -e "s|__MARS_VERSION__|$mars_version|" \
  -e "s|__MARS_BUILD_NUMBER__|$build_number|" \
  -e "s|__MARS_SOURCE_COMMIT__|$source_commit|" \
  -e "s|__MARS_BUILD_CHANNEL__|$build_channel|" \
  -e "s|__MARS_FEED_URL__|$feed_url|" \
  "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
identity=${MARS_SIGN_IDENTITY:--}
codesign --force --sign "$identity" "$app/Contents/MacOS/mars-core"
codesign --force --sign "$identity" "$app/Contents/MacOS/mars-extract"
# Remove only prohibited attributes from this disposable staged bundle.
xattr -dr com.apple.FinderInfo "$app" 2>/dev/null || true
xattr -dr com.apple.ResourceFork "$app" 2>/dev/null || true
codesign --force --sign "$identity" "$app"
codesign --verify --strict --deep "$app"
if [ -e "$destination" ]; then
    mv "$destination" "$stage/previous.app"
fi
published=false
if mv "$app" "$destination"; then
    # The destination file provider may attach FinderInfo during publication.
    # This is still the new disposable build, never the previous bundle.
    xattr -dr com.apple.FinderInfo "$destination" 2>/dev/null || true
    xattr -dr com.apple.ResourceFork "$destination" 2>/dev/null || true
    if codesign --verify --strict --deep "$destination"; then
        published=true
    fi
fi
if [ "$published" != true ]; then
    if [ -e "$destination" ] || [ -L "$destination" ]; then
        rm -rf "$destination"
    fi
    if [ -e "$stage/previous.app" ]; then
        trap - EXIT
        mv "$stage/previous.app" "$destination"
    fi
    exit 1
fi

# Keep the test entry point out of the app bundle.
cp "$logo" target/release/BrandMark.png
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    -D MARS_RUNNER_TEST macos/mars.swift macos/Features/*.swift tests/runnercheck.swift -o target/release/runner-check
target/release/runner-check --offline
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    macos/Features/terminal.swift tests/terminalcheck.swift -o target/release/terminal-check
target/release/terminal-check
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    -D MARS_UPDATER_TEST macos/Features/*.swift tests/updatercheck.swift -o target/release/updater-check
python3 tests/updater_check.py target/release/updater-check
python3 tests/runner_check.py target/release/runner-check

# Only hosted ephemeral runners exercise the real Keychain. Local builds use
# the injected key above and never create test secrets in the user's account.
if [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] && [ "${GITHUB_ACTIONS:-}" = true ]; then
    xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
        -D MARS_KEYCHAIN_TEST macos/mars.swift macos/Features/*.swift tests/keychaincheck.swift -o target/release/keychain-check
    python3 tests/keychain_check.py target/release/keychain-check
fi

# Only capture the isolated test harness with synthetic conversation data.
if [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] && [ "${GITHUB_ACTIONS:-}" = true ]; then
    target/release/runner-check --snapshots
fi
