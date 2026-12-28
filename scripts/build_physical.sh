#!/bin/sh
# The workload uses the real SwiftUI workspace with a disposable profile.
set -eu
cd "$(dirname "$0")/.."
test "$(uname -s)" = Darwin && test "$(uname -m)" = arm64 || exit 2
cargo build --locked --release
mkdir -p target/physical
cp target/release/mars-core target/physical/
cp assets/brand/mars-logo-master.png target/physical/BrandMark.png
target/physical/mars-core providers > target/physical/Providers.json
xcrun swiftc -swift-version 5 -target arm64-apple-macosx13.0 -O macos/Extract.swift -o target/physical/mars-extract
xcrun swiftc -swift-version 5 -target arm64-apple-macosx13.0 -parse-as-library -O \
  -D MARS_RUNNER_TEST -D MARS_PHYSICAL macos/Mars.swift macos/Features/*.swift tests/RunnerCheck.swift tests/Physical.swift \
  -o target/physical/mars-physical
