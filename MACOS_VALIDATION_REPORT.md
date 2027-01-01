# macOS validation report

## Environment (this host)

- MacBook Air class machine: Apple M2, 8 GB unified memory, macOS 27.2.1 (26B131), ~258 GB free.
- Toolchains: Rust 1.100.1 (Homebrew/rustup), Swift 6.4.2 driver via **Command Line Tools only**.
  `xcode-select -p` → `/Library/Developer/CommandLineTools`; no `/Applications/Xcode.app`.
  `xcodebuild` is unavailable, and the local Swift frontend cannot expand SwiftUI macros
  (`SwiftUIMacros` plugin missing), so `sh scripts/mac.sh` cannot compile the app locally.
  This is an environment limit, not an app result: `swiftc -parse` succeeds.

## What is verified

- Headless suite (`sh scripts/verify.sh`) in an isolated worktree: formatting, Clippy `-D
  warnings`, debug/release builds, 29 Rust tests, 5 storage, 10 CLI, 16 vault, 2 attachment,
  2 RSS tests, release repeats, and the loopback protocol check — all passing (see
  TEST_REPORT.md for the canonical record and counts per commit).
- Opt-in encrypted-search profile on this M2: `reports/encrypted-search-macos.json`
  (30 fresh-helper searches over 100,000 synthetic messages; median 11.401 ms).
- Hosted macOS CI at `5f6af94` passed the SwiftUI build, runner integration, and Keychain
  round trip (TEST_REPORT.md). The native slice after `941016f` has **not** yet had a hosted
  macOS run because the push path is currently blocked (invalid `gh` HTTPS token; the
  available SSH key is a deploy key for a different repository).

## Blocked gates (require Xcode + this physical machine)

| Gate | Status | How to run |
|---|---|---|
| `scripts/mac.sh` full local build + RunnerCheck + KeychainCheck | BLOCKED (no Xcode) | Install Xcode, `xcode-select -s /Applications/Xcode.app`, run `sh scripts/mac.sh` |
| Cold/warm startup, idle 5/30 min, RSS vs 100 MB ceiling | NOT MEASURED | `sh scripts/profile_macos.sh` (Instruments if Xcode present; `footprint` + `scripts/client_rss.py` meanwhile) |
| Instruments Allocations/Leaks/Time Profiler, Memory Graph | BLOCKED (no Xcode) | Profile `target/Mars.app` per scripts/profile_macos.sh notes |
| VoiceOver/keyboard-only pass, light/dark visual QA | NOT MEASURED | Manual pass; record in ACCESSIBILITY_REPORT.md |
| Sleep/wake, window close/reopen, low-memory behavior | NOT MEASURED | Manual scenarios after startup measurements |
| GGUF Metal run, thermal/energy | NOT MEASURED | Requires a trusted local llama-cli + model sized for 8 GB |

## Reproduction

    sh scripts/verify.sh
    cargo test --locked --release encrypted_search_profile -- --ignored --nocapture
    sh scripts/mac.sh            # requires Xcode; see DEVELOPMENT.md
    python3 scripts/client_rss.py <Mars PID> --seconds 60
    sh scripts/profile_macos.sh  # physical-Mac harness; marks unavailable tools explicitly

## Follow-up validation scope

This checkout runs on Linux. The recorded M2 trial predates the custom port picker, branch actions and bounded renderer. Recheck loopback trust and actual model IDs before trying Qwen on 18081 or Bonsai on 18082. Both ports are historical configuration hints. Verify stream, stop, recovered draft, explicit history, switching and encrypted reload against each server. Test two windows across vault switches and removal with a recovery copy. Inspect pause and resume while streaming a table and partial code fence. Repeat with VoiceOver and keyboard only. Hosted runs cannot close these checks.
