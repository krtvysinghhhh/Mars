# Audit report — Mars at `d437fea` (2026-12-25)

> Historical evidence applies to the revisions and environments described below. Recheck open issues against the target build.

This audit covered build health, security-sensitive paths, tests, performance
measurements and documentation at `d437fea`. Checks ran on an M2 Mac. UI
observations came from 24 December and did not cover the later changes.

## Repository state

- Branch `dev/headless-core` advanced from `88aac6b` to `d437fea` by fast-forward.
  The working tree was clean and the stash was empty.
- PR #1 remains a draft. CI for `d437fea`: Ubuntu passed on both runs; macOS jobs
  were still queued at audit time (GitHub arm64 capacity delays are common; two
  earlier cancellations at `558a368` never acquired a runner and passed on rerun).

## Build and tests (executed 2026-12-25)

| Check | Result |
|---|---|
| `cargo fmt --check` | pass |
| `cargo clippy --locked --all-targets -- -D warnings` | pass |
| `cargo test --locked` | pass — 38 tests, 1 ignored (opt-in profile) |
| `sh scripts/mac.sh` | pass — bundle, ad-hoc signing, Swift runner integration |
| `sh scripts/verify.sh` | pass at `558a368`; rerun recorded in docs/testing.md updates |

RunnerCheck covers: streaming, stop→draft→discard, rename (new), dead-provider
`errorText` (new), credential mismatch rejection before launch, catalog scan with
directory-alias rejection, GGUF plan/select, second-worker refusal, vault verify.

## Defects found in this audit

1. **Documentation duplication**: `reports/requirements.md` (2026-12-24, v2.6.7 ref
   `e78283a`) and `reports/opencode.md` (upstream `990ce89a`) overlap.
   Disposition: keep both, cross-referenced; the latter is canonical for capability
   detail, the former for the release-tag snapshot. No code impact.
2. **Missing handoff/design docs**: docs/testing.md, docs/design.md,
   reports/review.md and docs/release-notes.md were added during the audit.
3. **Spec deviations** (documented, not silently "fixed"): window default/min sizes
   and inspector width differ from the Stitch spec; no airgap toggle (per-message
   network consent instead); no divider double-click reset. See docs/design.md.
4. **Timeline refresh**: timeline load
   dropped while a helper was active. Fix (`pendingTimeline`) is in `e921b4d`;
   the fix still needed a desktop retest at the time of the audit.
5. **Open by design/disabled**: automatic task execution, agent registry, terminal,
   MCP/plugins — controls that exist are wired to real (non-executing) operations;
   nothing is simulated.

## Security observations

- Vault key handling unchanged: Keychain-backed, injected synthetic keys in test
  builds only; no credentials in logs/commits (RunnerCheck asserts mismatch rejection
  before process launch; malformed-token regression exists in the Python suites).
- Network: app has no listener; outbound calls only to user-selected providers/
  loopback endpoints; cloud sends require per-message consent state.
- Attachment policy: rooted, no-follow reads; canonical-path enforcement for scans
  and vault parents (alias regressions covered).
- Signing: ad-hoc only. Developer ID/notarization remains an external blocker.

## Performance observations

- Idle footprint 43 MB / RSS 86.6 MB measured 2026-12-23 (single instance, no helper).
- Bonsai 9B Metal decode ≈20 tok/s via existing patched llama-server (2026-12-24);
  stock llama.cpp 1.1.1 cannot load tensor type 143. Inference memory reported
  separately (445–594 MB footprint for the server process).
- 60-minute soak still incomplete (25.2 min sampled; see reports/macos.md).

## Documentation accuracy

Reports were appended, not rewritten, preserving provenance. Scores in
reports/qualification.md are unchanged by source-only improvements, per that file's
own evidence rules. `reports/macos.md` remains the 2026-12-24 record;
the consolidated final physical pass (one launch at HEAD) is still to be executed
and appended.

## Mars review acceptance — 28 December 2026

### Checkpoint

Branch: `fix/mars-review`. The preceding code-and-test candidate `0612a763298feca2aa7982bcd1ff4523aa430855` passed both hosted CI jobs in run 52258430146. This checkpoint includes the subsequent theme contrast correction and its native regression; the latest signed bundle was built from these shipping sources. The original checkout was clean at `04910a6` and was not changed. Direct Git fetch is blocked by DNS; source updates were made through GitHub with ordinary forward commits. No merge or force push, installed application replacement, model download, paid request, or Keychain modification took place.

### Engineering acceptance ledger

| ID | Gate | Status | Evidence / remaining action |
|---|---|---|---|
| B-01 | Rust 1.88.0 Clippy | PASS | `rustup run 1.88.0 cargo clippy --all-targets -- -D warnings` completed successfully. |
| B-02 | Newest complete installed Rust Clippy | PASS | Homebrew Rust/Cargo 1.100.1; `/opt/homebrew/bin/cargo clippy --all-targets -- -D warnings` exit 0. Rustup 1.97.1 has cargo but no rustc installed, so do not identify it as a complete compiler check. |
| B-03 | Formatting | PASS | `cargo fmt --all -- --check` exit 0. |
| B-04 | Full local Rust tests | FAIL | `cargo test --all-targets`: 74 passed, 2 failed, 1 ignored in lib; download resume failed at `TcpListener::bind` (EPERM), sandboxed echo exited 71. Independent Python bind and `sandbox-exec` probes reproduced these host denials. No assertions removed. |
| B-05 | Full `scripts/verify.sh` | FAIL | Same Rust test failures prevent later suites from running in sequence. Earlier branch `04910a6` passed hosted Ubuntu and macOS run 52223804758; Run 52257550977 passed native Rust and CLI checks, then failed a wall-clock interval vault test on macOS. `0612a76` adds a deterministic 599/600/900-second boundary regression and validates actual occurrence records in the wall-clock CLI fixture without changing production scheduling. Rust 1.88.0 targeted regression 1/1 and Python vault 21/21 passed; exact code run 52258430146 completed successfully on both Ubuntu and macOS, including native app and installer tests. Local `verify.sh` remains blocked by the managed runtime. |
| B-06 | Swift and ARM64 build/sign | PASS | Native compile and `codesign --verify --strict --deep` succeeded for the contrast-corrected app bundle in a private temporary build directory. SHA-256 of Mars `a925ed919cfdf2b6c83c0c237cdc127cea12ac5566d04face384ebc27d273abb`; mars-core `0cc1408de012d5a5836db27b0cc80e61226ce62a941d847ac7c944a7a6512ca3`; mars-extract `c2360e683fa87f880c61bbdd79708d5722321143645e42b885de98020669875d`. `lipo -archs` returned `arm64` for Mars, mars-core, mars-extract. FinderInfo on a file-provider bundle caused deterministic signing failure; a disposable probe confirmed success after removal and in non-synced staging. `cf3ca10` limits cleanup to generated candidate; strict signing preserved. |
| B-07 | Full local `scripts/mac.sh` | FAIL | Native offline direct-image and PDF preflight passed; HTTP fixture bind failed with EPERM. `MARS_BUILD_DIR` allows a verified app to survive file-provider metadata. |
| B-08 | Installer rotation/rollback | PASS | `MARS_BUILD_DIR=<private signed build directory> python3 tests/install.py` exit 0; disposable copies exercised active-app refusal, stage/rotate/register failures, rollback, and rejection of install/backup directories as build output. `000e256`; repeated against the contrast-corrected signed bundle with exit 0. No live install. |
| C-01 | Existing genuine CPU model | PASS | No download: existing Bonsai 9B PTQ1_0 weights (1.9 GB), compatible installed llama-completion, `mars-core gguf-stdin ... 8589934592 cpu 32`. Synthetic prompt generated Mars; a direct subprocess measurement returned exit 0, 7 pipe chunks, first visible chunk 5206 ms, wall 6572 ms. Chunks are not tokenizer tokens. |
| C-02 | Real native SwiftUI Runner inference/cancel | PASS | `sh scripts/build_physical.sh` exit 0; `target/physical/mars-physical --physical --footprint 0 - - bonsai-9b <engine> <weights>` exit 0. Offscreen Workspace with disposable vault, genuine CPU inference 4916 ms first visible, 14694 ms wall; cancellation 92.6 ms after first visible, vault verify passed, one cycle (21.48 s). Not the installed-app composer acceptance. |
| C-03 | Installed app model connection/discovery/restart/streaming | BLOCKED | Existing app not replaced; managed host denies loopback bind and writes outside the working directory. Need physical app session with exact signed candidate after CI; existing offline model is available. |
| C-05 | Existing OpenCode configuration inventory | PASS | Read only the provider/model ID fields from `~/.config/opencode/opencode.json`: bonsai / Ternary-Bonsai-2-9B-PTQ1_0, local-qwen / default_model, local-bonsai / bonsai-9b, local-medgemma / medgemma-4b-it. Existing Bonsai and MedGemma GGUFs found. No credential values inspected or printed, no config changes or provider requests. This does not prove OpenCode transport integration. |
| C-04 | Cloud provider authentication/tool calling | BLOCKED | No key or paid request authorized. Read-only Keychain metadata probe returned -50 with both noninteractive LAContext and deprecated noninteractive UIFail; no credential contents requested or printed. No evidence that changing app Keychain code would solve the managed-host restriction; hosted/disposable and actual app diagnostics required. |
| D-01 | Native M2 app footprint sample | PASS | Native offscreen harness: idle 28,787,624 bytes, peak app 38,241,216 bytes; maximum measured 500 ms heartbeat gap 528 ms; thermal raw state 0 throughout. Excludes simultaneous inference worker; no claim of aggregate 100 MB or full performance gate. |
| D-03 | OCR in native physical workload | FAIL | The physical JSONL recorded `ocr: failed` despite exit 0 and successful model inference/cancellation. An independent native Vision probe using the same synthetic bitmap and fast recognition returned `com.apple.Vision` code 8, `Failed to create CVPixelBuffer` and exited 1, including an independent CPU-only retry. No app-specific cause established; no security fallback introduced. PDF, history, conversation switching, automation review and vault verification completed. |
| D-02 | 60-minute installed-device soak, combined RAM, system swap/energy and token rate | UNTESTED | One short workload only. Need full end-to-end measurement on physical M2. |
| E-01 | T3 Code / OpenCode parity | UNTESTED | Existing `reports/opencode.md` is an earlier partial source audit, not acceptance. Current upstream README references below; implementation and deeper comparison remain. |
| F-01 | Regression security/persistence suites | PASS | Standalone `tests/storage.py` (5), `tests/vault.py` (21), `tests/plugins.py` (5), `tests/attachment.py` (3), `tests/client_rss.py` (3), `tests/physical.py` (5) exit 0. Rust plugin missing-key, write limit, bidi, atomic review, MCP IPv6 and hub tests passed in the 74 successful library tests. |
| F-02 | Full socket and command security integration | BLOCKED | `tests/cli.py` 12 tests, 3 errors at socket bind; `tests/mcp.py` 3 errors at bind. No unsafe local fallback. Re-run on unrestricted native host and hosted CI. |
| G-01 | Encrypted disposable vault | PASS | 21 vault fixtures and native workload final verify passed. Installed app restart, migration compatibility and real provider persistence still UNTESTED. |
| H-01 | Native capture matrix | PASS | `target/release/runner-check --snapshots` exit 0, 28 synthetic offscreen native PNGs, seven sections × light/dark × 920×620/1280×840. Chat captures manually inspected: logo and assistant heading absent, sidebar Mars text present, long conversation and model truncation visible. `ab9b7a0` removes remaining chat placeholder branding found during inspection. Final `--snapshots` rerun exit 0, 28 PNGs; repeated `target/release/runner-contrast --snapshots` after contrast fix, exit 0 and 28 native capture records; manually checked final 1280×840 dark and 920×620 light chat images: “Ask anything…” and only text Mars in the sidebar. Captures are synthetic native view fixtures, not running installed app screens. |
| H-02 | Installed UI visual acceptance | UNTESTED | Offscreen synthetic screenshots are not installed-app interaction, no full live state matrix. Native contrast regression below verifies token values against five resolved surfaces; rendered dynamic-control and icon acceptance remains untested. |
| H-03 | Native theme token contrast | PASS | Reproduced with native SwiftUI Color to sRGB: prior essential border minimum 2.77 light, 2.91 dark, accent 4.48 dark on selection. Corrected border tokens and accent fallback. `target/release/runner-contrast --contrast` exit 0: all 16 default theme/appearance combinations pass against main, sidebar, composer, selected and well surfaces. Read table below; live rendered controls remain untested. |
| I-01 | Keyboard-only and VoiceOver | UNTESTED | Need interactive Mac test; no accessibility acceptance claimed. |
| J-01 | Comprehensive regression and abnormal-condition matrix | UNTESTED | Independent checks above; run exact-head hosted suite, physical UI, real provider failure modes, security and recovery acceptance. |
| K-01 | Actual installed candidate, restart and rollback | BLOCKED | Owner approved replacement once exact-head CI passes. Managed workspace cannot write installed app location, and prior hosted macOS reruns can be capacity cancelled. Use existing installer on writable Mac environment after CI; no Keychain or vault changes. |
| L-01 | Documentation | PASS | This checkpoint records verified results and remaining limits; comprehensive README, architecture and troubleshooting reconciliation remains UNTESTED. |
| M-01 | Exact-head hosted CI / release qualification | BLOCKED | 52257550977 failed wall-clock vault assertion; deterministic regression fixed and targeted local checks passed. Code run 52258430146 completed successfully on Ubuntu and macOS. The contrast correction is locally built, tested and signed; run the exact new branch head workflow. Recheck the actual branch head (including this report) and its workflow; historical success is not current acceptance. No merge, release, notarization, or production-signing authorization. |

### Native contrast audit (default theme tokens)

The Swift regression uses actual `MarsTheme`/`DesignTokens` colors resolved via AppKit into sRGB under Aqua and Dark Aqua, with the WCAG relative-luminance formula. Each row shows the minimum primary text / secondary text / essential border / accent text ratio across main, sidebar, composer, selected and well surfaces. All 16 combinations pass 4.5:1 text and 3:1 boundary thresholds. Default Custom is included; arbitrary overrides, system semantic text colors, glow compositing, icons and focus-state pixel acceptance are not certified. The regression is executed by `scripts/mac.sh` and supports the standalone `--contrast` option.

| Theme | Light (primary / secondary / border / accent) | Dark (primary / secondary / border / accent) |
|---|---|---|
| System | 14.00 / 7.62 / 3.79 / 5.29 | 11.11 / 5.51 / 4.39 / 6.40 |
| Obsidian | 14.00 / 7.62 / 3.79 / 5.29 | 11.11 / 5.51 / 4.39 / 6.40 |
| Pure Black | 14.00 / 7.62 / 3.79 / 5.29 | 11.11 / 5.51 / 4.39 / 6.40 |
| Moonlight | 14.00 / 7.62 / 3.79 / 5.29 | 11.02 / 5.47 / 4.35 / 5.97 |
| Midnight Blue | 14.00 / 7.62 / 3.79 / 5.29 | 11.11 / 5.51 / 4.39 / 6.99 |
| Rose | 14.00 / 7.62 / 3.79 / 5.29 | 11.11 / 5.51 / 4.39 / 6.72 |
| Soft Light | 14.00 / 7.62 / 3.79 / 4.90 | 11.11 / 5.51 / 4.39 / 6.40 |
| Custom (defaults only) | 14.00 / 7.62 / 3.79 / 5.29 | 11.11 / 5.51 / 4.39 / 6.40 |

### Owner VoiceOver spot-check

1. Enable VoiceOver (Command–F5). Navigate sidebar with VO keys; check New Chat, Marsian, conversation titles, current selection, library destinations and Settings.
2. Focus a conversation, expose its row operations by keyboard, read full title; confirm menus can be opened and dismissed without a mouse.
3. Visit model selector, hear provider/model and status as words, select a model, then navigate to composer. Verify labeled attachments, tools, Agent/manual override, Send disabled/enabled, and Stop in flight.
4. Read streamed user/assistant content, message actions and any error; focus should return to composer when a menu is dismissed. Check both sizes and both light/dark.
5. Check a no-model first run in a disposable profile. The Connect a model affordance, errors and recovery actions must be identifiable without color or mouse. Report any focus trap or unlabeled control.

### Earlier twelve commits (selected diff review)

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

### Initial upstream checkpoint

Both repositories report MIT licenses. No upstream code or branding imported.

- [T3 Code 460c576](https://github.com/pingdotgg/t3code/tree/460c576c40773e03a83f3fa00b0a74c549a7fdae): README describes controlling installed agents, cross-agent handoffs, desktop/web/phone synchronization, remote access, worktrees, diff review, commit/push/PR. Mars presently has native workspace and its own bounded runtime; external agent/ACP control, remote clients, complete worktree and VCS lifecycle are gaps requiring architectural review and permissions, not claimed parity.
- [OpenCode d50b96e](https://github.com/anomalyco/opencode/tree/d50b96e1ecdc7f1515893d11d2dd7dab43b6c56f): README identifies build, read-only plan with command permission, and general subagent roles plus native desktop and terminal UI. Existing Mars source matrix documents partial agent, session, provider and workflow coverage; compare updated upstream docs and actual source before claiming complete parity.

## Storage recovery and native UI follow-up — December 28, 2026

The screenshots supplied by the owner showed an older installed build. The installed executable SHA-256 was `5ec2ba9961e4f216330980a49ff0281624ffea90c5f1da0255c2bb93b7d1b83c`; the preceding reviewed development build was different. The installed development vault's modification date was December 25, 19:55, before schema 5 was introduced. The code accepted schema 1–7 in validation, but normal encrypted unlock migrated only 5 and 6. The encrypted schema-4 regression now preserves an existing message through migration to 7. This is a concrete candidate explanation for the owner's symptom, not a diagnosis of the encrypted contents of their original vault. No owner Keychain item or vault was deleted, recreated or changed during testing.

- New chat keeps Welcome visible and displays a single separate recovery control when durable storage fails. Retry requests authorization of the existing key; failed unlock never silently creates a replacement vault or enables unapproved temporary chat.
- Sidebar uses text-only Mars, Projects and Files; the Files page lists validated user-selected attachments in the current workspace session, not generated images or general filesystem contents. It deliberately does not retain original file bytes or an unencrypted inventory across restarts.
- The composer picker lists previously authenticated, credential-bound cloud catalogs and successfully discovered local catalogs, with Connect separated from selection. Catalog success is not evidence that a chat request succeeds. Known local servers are rechecked without initiating model downloads; no paid request was made. New connections must use the existing authorization and consent workflow.
- Model detail displays published metadata, individual GGUF sizes, estimated memory fit on this Mac, unknown state where metadata is absent, and a per-file verified-download confirmation. Estimates are not measurements of the model's architecture, runtime or quality; actual download requires verified metadata and explicit confirmation.

### Execution evidence

| Check | Result |
|---|---|
| `cargo +1.88.0 clippy --all-targets -- -D warnings` and newest installed Rust equivalent | Pass, exit 0 |
| Encrypted old-schema upgrade regression (`cargo test --lib` focused vault test) | Pass, original message retained |
| `MARS_BUILD_DIR=<fresh temp directory> sh scripts/mac.sh` | Production native bundle built and signed; offline harness passed, full script stopped at loopback fixture bind (`PermissionError: Operation not permitted`) |
| `target/release/runner-check --offline` | Pass: disposable storage failure/reopen, native image and PDF checks, compatibility estimates, all measured default theme contrasts |
| `target/release/runner-check --snapshots` | Pass: 36 native offscreen fixture captures, 920×620 and 1280×840, light and dark. Welcome, recovery, Files and Models were visually inspected; synthetic examples, not screenshots of the owner's installed app |
| `MARS_BUILD_DIR=<signed build directory> python3 tests/install.py` | Pass: disposable installer rotation, active bundle detection and rollback |
| `codesign --verify --strict --deep <signed build>/Mars.app` | Pass |
| Owner's original vault recovery, live model/chat/tool calls, actual update and keyboard/VoiceOver interaction | Untested; original vault preserved, managed workspace cannot write to owner Applications, no paid/model download consent |

Prior hosted macOS jobs were canceled while waiting for a runner. Qualification of this exact new commit requires hosted checks. No merge or force push.
