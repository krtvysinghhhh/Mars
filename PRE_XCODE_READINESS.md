# Pre-Xcode readiness

State at `bbe6ec5` (dev/headless-core). Full Xcode is still downloading on the reference
M2 (`/Applications/Xcode.appdownload` present; `xcode-select -p` still points at Command
Line Tools). Hosted macOS CI is the Swift compile gate until Xcode lands.

## Verified without Xcode

- Headless suite locally: fmt, Clippy `-D warnings`, debug/release builds, 32 Rust tests
  (incl. new `timeline_bounds_and_scope`, `export_refuses_oversize_before_creating_file`),
  5 storage, 10 CLI, 16 vault, attachment/RSS/protocol checks, release repeats.
- Encrypted-search profile on the physical M2 (100k rows): fresh-helper median 11.401 ms.
- Dependency/license inventory regenerated from the lockfile: DEPENDENCY_AUDIT.md.
- Swift source parses (`swiftc -parse`); this is syntax only, **not** compilation.

## Implemented but unverified (needs hosted macOS CI or Xcode)

- Native sidebar/shell slice at `e1fef46` (NavigationSplitView, palette, shortcuts,
  inspector, SceneStorage, sidebar search, incremental streaming decode). Hosted runs were
  still queued at last check; check PR #1 before crediting any of it.

## Ready to run the moment Xcode is selected

    xcode-select -s /Applications/Xcode.app
    sh scripts/mac.sh                 # app build + RunnerCheck + hosted-only KeychainCheck gate
    sh scripts/profile_macos.sh       # footprint, descendant RSS, Instruments guidance
    python3 scripts/client_rss.py <Mars PID> --seconds 60   # idle / chat / streaming scenarios

Then record in MACOS_VALIDATION_REPORT.md: cold/warm startup, idle 5/30 min footprint and
CPU, repeated navigation retained growth, long-conversation (1k/10k/100k messages via the
bounded `timeline` operation), window close/reopen leaving no helpers, sleep/wake, and a
VoiceOver/keyboard-only pass (ACCESSIBILITY_REPORT.md gates).

## Explicitly not claimed

Physical GUI memory vs the 100 MB ceiling, startup timings, UI latency, energy/thermal
behavior, Metal inference on Apple Silicon, and any live-provider compatibility. No score in
REMEDIATION_STATUS.md was raised for the unverified slice.
