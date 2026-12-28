#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
test "$(uname -s)" = Darwin
xcrun swiftc -typecheck scripts/LiveProvider.swift
logo=assets/brand/mars-logo-master.png
test -s "$logo"
dimensions=$(sips -g pixelWidth -g pixelHeight "$logo" | awk '/pixelWidth/ {w=$2} /pixelHeight/ {h=$2} END {print w, h}')
read -r width height <<EOF
$dimensions
EOF
test "$width" -eq "$height"
test "$width" -ge 1024
cargo build --release --locked
# Build in a fresh directory so stale resources and Finder metadata on a
# previous bundle never enter the next signature.
stage=$(mktemp -d target/native.XXXXXX)
trap 'rm -rf "$stage"' EXIT
app="$stage/Mars.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -O macos/Extract.swift -o target/release/mars-extract
cp target/release/mars-core target/release/mars-extract "$app/Contents/MacOS/"
# Use the exact master artwork in the app UI and derive every icon size from it.
cp "$logo" "$app/Contents/Resources/BrandMark.png"
target/release/mars-core providers > target/release/Providers.json
cp target/release/Providers.json "$app/Contents/Resources/"
# Always generate a clean iconset. @2x filenames encode points, not pixels.
iconset="$stage/AppIcon.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
  double=$((size * 2))
  sips -z "$size" "$size" "$logo" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z "$double" "$double" "$logo" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
xcrun swift scripts/IconArchive.swift "$iconset" "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Mars</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>dev.mars.workspace</string>
<key>CFBundleName</key><string>Mars</string>
<key>CFBundleDisplayName</key><string>Mars</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
PLIST
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -parse-as-library -O macos/Mars.swift macos/Features/*.swift -o "$app/Contents/MacOS/Mars"
plutil -lint "$app/Contents/Info.plist"
identity=${MARS_SIGN_IDENTITY:--}
codesign --force --sign "$identity" "$app/Contents/MacOS/mars-core"
codesign --force --sign "$identity" "$app/Contents/MacOS/mars-extract"
codesign --force --sign "$identity" "$app"
codesign --verify --strict --deep "$app"
if [ -e target/Mars.app ] || [ -L target/Mars.app ]; then
    mv target/Mars.app "$stage/previous.app"
fi
if ! mv "$app" target/Mars.app; then
    if [ -e "$stage/previous.app" ]; then
        trap - EXIT
        mv "$stage/previous.app" target/Mars.app
    fi
    exit 1
fi
codesign --verify --strict --deep target/Mars.app

# Keep the test entry point out of the app bundle.
cp "$logo" target/release/BrandMark.png
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    -D MARS_RUNNER_TEST macos/Mars.swift macos/Features/*.swift tests/RunnerCheck.swift -o target/release/runner-check
target/release/runner-check --offline
python3 tests/runner_check.py target/release/runner-check

# Only hosted ephemeral runners exercise the real Keychain. Local builds use
# the injected key above and never create test secrets in the user's account.
if [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] && [ "${GITHUB_ACTIONS:-}" = true ]; then
    xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
        -D MARS_KEYCHAIN_TEST macos/Mars.swift macos/Features/*.swift tests/KeychainCheck.swift -o target/release/keychain-check
    python3 tests/keychain_check.py target/release/keychain-check
fi

# Only capture the isolated test harness with synthetic conversation data.
if [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] && [ "${GITHUB_ACTIONS:-}" = true ]; then
    target/release/runner-check --snapshots
fi
