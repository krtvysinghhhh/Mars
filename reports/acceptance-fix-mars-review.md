# Mars review acceptance — 28 December 2026

## Checkpoint

Branch: `fix/mars-review`. Code-and-test candidate: `0612a763298feca2aa7982bcd1ff4523aa430855`, tree `e087ae1bc37ca1e806708f16440457722d1b2729`. The isolated staged source produced exactly that tree hash with `git write-tree`. The signed application was built from `000e2563905d7894d38daab2bb081b84e8d1d820` (same shipping code; `0612a76` changes tests only). The original checkout was clean at `04910a6` and was not changed. Direct Git fetch is blocked by DNS; source updates were made through GitHub with ordinary forward commits. No merge or force push, installed application replacement, model download, paid request, or Keychain modification took place.

## Engineering acceptance ledger

| ID | Gate | Status | Evidence / remaining action |
|---|---|---|---|
| B-01 | Rust 1.88.0 Clippy | PASS | `rustup run 1.88.0 cargo clippy --all-targets -- -D warnings` completed successfully. |
| B-02 | Newest complete installed Rust Clippy | PASS | Homebrew Rust/Cargo 1.100.1; `/opt/homebrew/bin/cargo clippy --all-targets -- -D warnings` exit 0. Rustup 1.97.1 has cargo but no rustc installed, so do not identify it as a complete compiler check. |
| B-03 | Formatting | PASS | `cargo fmt --all -- --check` exit 0. |
| B-04 | Full local Rust tests | FAIL | `cargo test --all-targets`: 74 passed, 2 failed, 1 ignored in lib; download resume failed at `TcpListener::bind` (EPERM), sandboxed echo exited 71. Independent Python bind and `sandbox-exec` probes reproduced these host denials. No assertions removed. |
| B-05 | Full `scripts/verify.sh` | FAIL | Same Rust test failures prevent later suites from running in sequence. Earlier branch `04910a6` passed hosted Ubuntu and macOS run 52223804758; Run 52257550977 passed native Rust and CLI checks, then failed a wall-clock interval vault test on macOS. `0612a76` adds a deterministic 599/600/900-second boundary regression and validates actual occurrence records in the wall-clock CLI fixture without changing production scheduling. Rust 1.88.0 targeted regression 1/1 and Python vault 21/21 passed; exact code run 52258430146 started. |
| B-06 | Swift and ARM64 build/sign | PASS | Native compile and `codesign --verify --strict --deep` succeeded for the `000e256` app bundle in a private temporary build directory. SHA-256 of Mars `11dd269616940049dddb9153451d1efdfb974ca28fd43cd8421099c0e9a48266`; mars-core `0cc1408de012d5a5836db27b0cc80e61226ce62a941d847ac7c944a7a6512ca3`; mars-extract `c2360e683fa87f880c61bbdd79708d5722321143645e42b885de98020669875d`. `lipo -archs` returned `arm64` for Mars, mars-core, mars-extract. FinderInfo on a file-provider bundle caused deterministic signing failure; a disposable probe confirmed success after removal and in non-synced staging. `cf3ca10` limits cleanup to generated candidate; strict signing preserved. |
| B-07 | Full local `scripts/mac.sh` | FAIL | Native offline direct-image and PDF preflight passed; HTTP fixture bind failed with EPERM. `MARS_BUILD_DIR` allows a verified app to survive file-provider metadata. |
| B-08 | Installer rotation/rollback | PASS | `MARS_BUILD_DIR=<private signed build directory> python3 tests/install.py` exit 0; disposable copies exercised active-app refusal, stage/rotate/register failures, rollback, and rejection of install/backup directories as build output. `000e256`. No live install. |
| C-01 | Existing genuine CPU model | PASS | No download: existing Bonsai 9B PTQ1_0 weights (1.9 GB), compatible installed llama-completion, `mars-core gguf-stdin ... 8589934592 cpu 32`. Synthetic prompt generated Mars; a direct subprocess measurement returned exit 0, 7 pipe chunks, first visible chunk 5206 ms, wall 6572 ms. Chunks are not tokenizer tokens. |
| C-02 | Real native SwiftUI Runner inference/cancel | PASS | `sh scripts/build_physical.sh` exit 0; `target/physical/mars-physical --physical --footprint 0 - - bonsai-9b <engine> <weights>` exit 0. Offscreen Workspace with disposable vault, genuine CPU inference 4916 ms first visible, 14694 ms wall; cancellation 92.6 ms after first visible, vault verify passed, one cycle (21.48 s). Not the installed-app composer acceptance. |
| C-03 | Installed app model connection/discovery/restart/streaming | BLOCKED | Existing app not replaced; managed host denies loopback bind and writes outside the working directory. Need physical app session with exact signed candidate after CI; existing offline model is available. |
| C-05 | Existing OpenCode configuration inventory | PASS | Read only the provider/model ID fields from `~/.config/opencode/opencode.json`: bonsai / Ternary-Bonsai-2-9B-PTQ1_0, local-qwen / default_model, local-bonsai / bonsai-9b, local-medgemma / medgemma-4b-it. Existing Bonsai and MedGemma GGUFs found. No credential values inspected or printed, no config changes or provider requests. This does not prove OpenCode transport integration. |
| C-04 | Cloud provider authentication/tool calling | BLOCKED | No key or paid request authorized. Read-only Keychain metadata probe returned -50 with both noninteractive LAContext and deprecated noninteractive UIFail; no credential contents requested or printed. No evidence that changing app Keychain code would solve the managed-host restriction; hosted/disposable and actual app diagnostics required. |
| D-01 | Native M2 app footprint sample | PASS | Native offscreen harness: idle 28,787,624 bytes, peak app 38,241,216 bytes; maximum measured 500 ms heartbeat gap 528 ms; thermal raw state 0 throughout. Excludes simultaneous inference worker; no claim of aggregate 100 MB or full performance gate. |
| D-03 | OCR in native physical workload | FAIL | The physical JSONL recorded `ocr: failed` despite exit 0 and successful model inference/cancellation. An independent native Vision probe using the same synthetic bitmap and fast recognition returned `com.apple.Vision` code 8, `Failed to create CVPixelBuffer` and exited 1. No app-specific cause established; no security fallback introduced. PDF, history, conversation switching, automation review and vault verification completed. |
| D-02 | 60-minute installed-device soak, combined RAM, system swap/energy and token rate | UNTESTED | One short workload only. Need full end-to-end measurement on physical M2. |
| E-01 | T3 Code / OpenCode parity | UNTESTED | Existing `OPENCODE_PARITY_MATRIX.md` is an earlier partial source audit, not acceptance. Current upstream README references below; implementation and deeper comparison remain. |
| F-01 | Regression security/persistence suites | PASS | Standalone `tests/storage.py` (5), `tests/vault.py` (21), `tests/plugins.py` (5), `tests/attachment.py` (3), `tests/client_rss.py` (3), `tests/physical.py` (5) exit 0. Rust plugin missing-key, write limit, bidi, atomic review, MCP IPv6 and hub tests passed in the 74 successful library tests. |
| F-02 | Full socket and command security integration | BLOCKED | `tests/cli.py` 12 tests, 3 errors at socket bind; `tests/mcp.py` 3 errors at bind. No unsafe local fallback. Re-run on unrestricted native host and hosted CI. |
| G-01 | Encrypted disposable vault | PASS | 21 vault fixtures and native workload final verify passed. Installed app restart, migration compatibility and real provider persistence still UNTESTED. |
| H-01 | Native capture matrix | PASS | `target/release/runner-check --snapshots` exit 0, 28 synthetic offscreen native PNGs, seven sections × light/dark × 920×620/1280×840. Chat captures manually inspected: logo and assistant heading absent, sidebar Mars text present, long conversation and model truncation visible. `ab9b7a0` removes remaining chat placeholder branding found during inspection. Final `--snapshots` rerun exit 0, 28 PNGs; manually checked final 1280×840 dark and 920×620 light chat images: “Ask anything…” and only text Mars in the sidebar. Captures are synthetic native view fixtures, not running installed app screens. |
| H-02 | Installed UI visual acceptance | UNTESTED | Offscreen synthetic screenshots are not installed-app interaction, no full live state matrix. Static token contrast audit below identified failures; rendered control/icon/text acceptance remains untested. |
| H-03 | Static theme control contrast | FAIL | WCAG relative-luminance formula on default base surfaces finds 2.99:1 on light themes and 2.91:1 on Moonlight dark, below 3:1. All tested primary and secondary text tokens exceed 4.5:1. See table below; no claim for dynamic system text, gradients, selected/focused states or arbitrary custom palettes. |
| I-01 | Keyboard-only and VoiceOver | UNTESTED | Need interactive Mac test; no accessibility acceptance claimed. |
| J-01 | Comprehensive regression and abnormal-condition matrix | UNTESTED | Independent checks above; run exact-head hosted suite, physical UI, real provider failure modes, security and recovery acceptance. |
| K-01 | Actual installed candidate, restart and rollback | BLOCKED | Owner approved replacement once exact-head CI passes. Managed workspace cannot write installed app location, and prior hosted macOS reruns can be capacity cancelled. Use existing installer on writable Mac environment after CI; no Keychain or vault changes. |
| L-01 | Documentation | PASS | This checkpoint records verified results and remaining limits; comprehensive README, architecture and troubleshooting reconciliation remains UNTESTED. |
| M-01 | Exact-head hosted CI / release qualification | BLOCKED | 52257550977 failed wall-clock vault assertion; deterministic regression fixed and targeted local checks passed. Code run 52258430146 was in progress at recording; prior evidence-report run 52258701930 queued macOS and executing Ubuntu. Recheck the actual branch head (including this report) and its workflow; historical success is not current acceptance. No merge, release, notarization, or production-signing authorization. |

## Static contrast audit (base tokens only)

Computed WCAG `(Llighter + 0.05)/(Ldarker + 0.05)` from the actual `MarsTheme.Style`, `surface` and `DesignTokens` hex RGB values in `macos/Features/Theme.swift`, minimum across main, sidebar and composer default surfaces with zero ambient glow. Each row is primary text / secondary text / essential border / accent against base surfaces. This is a reproducible static screening, not measured UI pixel acceptance; populated custom overrides, macOS semantic colors, gradients, signed-in states, icons, focus indicators and selected controls still require rendered testing. Values rounded to two decimals.

| Theme | Light (primary / secondary / border / accent) | Dark (primary / secondary / border / accent) |
|---|---|---|
| System | 15.14 / 8.24 / **2.99** / 5.72 | 12.40 / 6.15 / 3.27 / 5.00 |
| Obsidian | 15.14 / 8.24 / **2.99** / 5.72 | 12.45 / 6.18 / 3.29 / 5.02 |
| Pure Black | 15.14 / 8.24 / **2.99** / 5.72 | 14.65 / 7.27 / 3.87 / 5.91 |
| Moonlight | 15.14 / 8.24 / **2.99** / 5.72 | 11.02 / 5.47 / **2.91** / 5.97 |
| Midnight Blue | 15.14 / 8.24 / **2.99** / 5.72 | 11.91 / 5.91 / 3.14 / 7.49 |
| Rose | 15.14 / 8.24 / **2.99** / 5.72 | 11.77 / 5.84 / 3.11 / 7.12 |
| Soft Light | 15.11 / 8.23 / **2.99** / 5.29 | 12.43 / 6.17 / 3.28 / 7.17 |
| Custom (defaults only) | 15.14 / 8.24 / **2.99** / 5.72 | 12.40 / 6.15 / 3.27 / 5.00 |

Further visual changes should follow installed-app connectivity verification per requested ordering.

## Owner VoiceOver spot-check

1. Enable VoiceOver (Command–F5). Navigate sidebar with VO keys; check New Chat, Marsian, conversation titles, current selection, library destinations and Settings.
2. Focus a conversation, expose its row operations by keyboard, read full title; confirm menus can be opened and dismissed without a mouse.
3. Visit model selector, hear provider/model and status as words, select a model, then navigate to composer. Verify labeled attachments, tools, Agent/manual override, Send disabled/enabled, and Stop in flight.
4. Read streamed user/assistant content, message actions and any error; focus should return to composer when a menu is dismissed. Check both sizes and both light/dark.
5. Check a no-model first run in a disposable profile. The Connect a model affordance, errors and recovery actions must be identifiable without color or mouse. Report any focus trap or unlabeled control.

## Earlier twelve commits (selected diff review)

These commits belong in the candidate as mutually dependent functionality and security hardening, subject to full qualification. This is a selected diff review, not an independent audit of every changed line.

| Commit | Change and remaining risk | Coverage |
|---|---|---|
| c4b2de8 | Documents initial restricted baseline; historical results cannot certify this candidate. | Documentation only. |
| e4e53ab | Bounded discovery retry allowance, distinct standard completions, opt-in provider probe; live authentication and billing risks remain. | Retry delay, provider routing and completion tests. |
| 0e8b922 | Native icon assembly and SwiftUI state compatibility; bundle-level verification required. | Native compile and strict signature evidence. |
| 2ea9c83 | Separate media/input/output budget, payload preflight; estimates and provider-specific limits require live comparison. | Context overflow, newest history pairs, native PDF/image preflight. |
| 40a819c | Reject partial plugin tools, constrain expansion, prevent model-size overflow; further malicious input review. | Saturation and partial-tool regression. |
| 1537544 | Schema 7 persisted guard and schedules; migration, lease and restart behavior require qualification. | Expiry, retry and vault fixture tests. |
| b157a80 | Bounded approvals, MCP protocol negotiation, scheduling UI, sandbox and hybrid-GGUF route; live MCP and shell remain blocked. | Native CPU generation and cancellation passed; loopback protocol/socket tests blocked locally. |
| 9dc3e8e | Native footprint workload fixture; distinguish app and inference worker and real vs synthetic scenarios. | Short native workload passed; 60-minute and combined RAM open. |
| 3ef5da0 | Fresh bundle staging, insufficient when the repository itself is a file-provider folder. | Reproduced and fixed with `cf3ca10`; strict ad hoc signature in non-synced directory. |
| d5c8db3 | Offline consent preflight, does not prove actual remote media upload. | Native image/PDF harness passed. |
| 162d813 | Pin plugin state I/O to single-link regular files; rollback validation. | Plugin registry links and missing-state regression passed. |
| b3b7a65 | Qualification documents and earlier measurements; update stale status before release. | Documentation only. |

## Initial upstream checkpoint

Both repositories report MIT licenses. No upstream code or branding imported.

- [T3 Code 460c576](https://github.com/pingdotgg/t3code/tree/460c576c40773e03a83f3fa00b0a74c549a7fdae): README describes controlling installed agents, cross-agent handoffs, desktop/web/phone synchronization, remote access, worktrees, diff review, commit/push/PR. Mars presently has native workspace and its own bounded runtime; external agent/ACP control, remote clients, complete worktree and VCS lifecycle are gaps requiring architectural review and permissions, not claimed parity.
- [OpenCode d50b96e](https://github.com/anomalyco/opencode/tree/d50b96e1ecdc7f1515893d11d2dd7dab43b6c56f): README identifies build, read-only plan with command permission, and general subagent roles plus native desktop and terminal UI. Existing Mars source matrix documents partial agent, session, provider and workflow coverage; compare updated upstream docs and actual source before claiming complete parity.

## Resume instructions

Check exact remote head and workflow jobs. Keep all gates open unless there is execution evidence. Build with `MARS_BUILD_DIR=$(mktemp -d /tmp/mars-build.XXXXXX) sh scripts/mac.sh` on a Mac where the native loopback fixtures are allowed; if installing, use the same explicit build directory with the existing rollback-safe installer after owner approval and green exact-head CI. Reproduce the installed-app acceptance with the existing Bonsai CPU model first; no model downloads, Keychain changes or paid calls. Use disposable vaults and preserve original installed bundle. Do not merge.
