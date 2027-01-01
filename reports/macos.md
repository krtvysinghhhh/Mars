# macOS validation report

> Historical evidence applies to the revisions and environments described below. Recheck open issues against the target build.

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
  docs/testing.md for the canonical record and counts per commit).
- Opt-in encrypted-search profile on this M2: `reports/encrypted-search-macos.json`
  (30 fresh-helper searches over 100,000 synthetic messages; median 11.401 ms).
- Hosted macOS CI at `5f6af94` passed the SwiftUI build, runner integration, and Keychain
  round trip (docs/testing.md). The native slice after `941016f` has **not** yet had a hosted
  macOS run because the push path is currently blocked (invalid `gh` HTTPS token; the
  available SSH key is a deploy key for a different repository).

## Blocked gates (require Xcode + this physical machine)

| Gate | Status | How to run |
|---|---|---|
| `scripts/mac.sh` full local build + RunnerCheck + KeychainCheck | BLOCKED (no Xcode) | Install Xcode, `xcode-select -s /Applications/Xcode.app`, run `sh scripts/mac.sh` |
| Cold/warm startup, idle 5/30 min, RSS vs 100 MB ceiling | NOT MEASURED | `sh scripts/profile_macos.sh` (Instruments if Xcode present; `footprint` + `scripts/client_rss.py` meanwhile) |
| Instruments Allocations/Leaks/Time Profiler, Memory Graph | BLOCKED (no Xcode) | Profile `target/Mars.app` per scripts/profile_macos.sh notes |
| VoiceOver/keyboard-only pass, light/dark visual QA | NOT MEASURED | Manual pass; record in docs/accessibility.md |
| Sleep/wake, window close/reopen, low-memory behavior | NOT MEASURED | Manual scenarios after startup measurements |
| GGUF Metal run, thermal/energy | NOT MEASURED | Requires a trusted local llama-cli + model sized for 8 GB |

## Reproduction

    sh scripts/verify.sh
    cargo test --locked --release encrypted_search_profile -- --ignored --nocapture
    sh scripts/mac.sh            # requires Xcode; see docs/development.md
    python3 scripts/client_rss.py <Mars PID> --seconds 60
    sh scripts/profile_macos.sh  # physical-Mac harness; marks unavailable tools explicitly

## Follow-up validation scope

This checkout runs on Linux. The recorded M2 trial predates the custom port picker, branch actions and bounded renderer. Recheck loopback trust and actual model IDs before trying Qwen on 18081 or Bonsai on 18082. Both ports are historical configuration hints. Verify stream, stop, recovered draft, explicit history, switching and encrypted reload against each server. Test two windows across vault switches and removal with a recovery copy. Inspect pause and resume while streaming a table and partial code fence. Repeat with VoiceOver and keyboard only. Hosted runs cannot close these checks.

## Physical acceptance report — 2026-12-24

Hardware: MacBook Air M2 (8 GB unified memory, 512 GB SSD), macOS 27.2.1 (26B131).
Toolchains: Xcode 27.3 (27C47), Swift 6.4.4, Rust 1.100.1, Metal compiler present.
Branch `dev/headless-core`; verification started at `86a3d589` (remote also at that SHA;
local tree was fast-forwarded from `936f6a2`, clean, no local changes lost).

Gate legend: PASS = measured/exercised with evidence; FAIL = reproduced defect;
BLOCKED = cannot complete without approval/credentials/signing/another session;
UNTESTED = not exercised this run. Code-level and physical evidence are distinguished.

### Environment — PASS (code-level)

- Physical arm64 M2 confirmed (`uname -m` = arm64, Apple M2, 8,589,934,592 bytes RAM).
- Instruments.app is not present in this Xcode install (only the toolchain); `footprint`,
  `top`, `ps`, `memory_pressure` and `/usr/bin/time -l` were used instead.

### Native application — mixed

Physical inspection was performed by screenshot during the morning session and then
stopped per the non-disruptive directive; remaining checks are code-level.

| Gate | Result | Evidence |
|---|---|---|
| Launch, sidebar, conversations, projects | PASS (physical) | Screenshots: sidebar list, archived group, project scope |
| Streaming + cancellation | PASS (code) | RunnerCheck: partial stream → stop → draft → discard; Bonsai server stream |
| Markdown / code / tables / math | PASS (physical) | Rich-content screenshot: table grid, tinted code, π × 2², link stripped to text |
| Timeline paging (large history) | PASS (physical) | 61-message session loads newest 50, auto-scrolls to latest |
| Edit / branch / regenerate | PASS (code) | RunnerCheck fork-before/branch; menu on user messages |
| Search | PASS (code) | RunnerCheck `find` → matches; dismissal via `resetScope` clears matches |
| Pin / archive | PASS (code) | `flags` op tests |
| Rename conversation | PASS (code) | New `rename` op 2026-12-24; Rust + runner tests |
| Settings (storage/project/provider) | PASS (physical+code) | Settings screenshot; verify op in runner |
| Command palette | PASS (physical) | Cmd+K sheet screenshot |
| Keyboard shortcuts | PASS (physical+code) | Cmd+K, Cmd+,, Cmd+1 exercised; map in docs/design.md |
| Multiple windows / isolation | UNTESTED | Single WindowGroup window; SceneStorage scopes session/provider; no multi-window test this run |
| Encrypted storage + Keychain | PASS (code/hosted) | Vault suites; hosted Keychain round trip in CI history; local test builds use injected keys only |
| Branding / icon | PASS (physical) | Official artwork in sidebar, empty state and app icon |

Defects repaired this run:

1. Timeline load dropped when requested while a helper run was active — now queued
   (`pendingTimeline`) and drained on the next run completion.
2. Last timeline row crowded/clipped by the composer — scroll content gained bottom
   padding.
3. Failed chat runs invisible on non-empty timelines — dismissible error banner
   (2026-12-23) plus dead-provider `errorText` regression test (2026-12-24).

### Local inference — PASS for Bonsai, BLOCKED for Qwen 35B

- Bonsai 9B (`~/AI/bonsai-9b/Ternary-Bonsai-2-9B-PTQ1_0.gguf`, 1.9 GB) is **not** loadable
  by stock llama.cpp 1.1.1: tensor type 143 is rejected (`should be in [0, 44)`). The
  existing patched runtime `llama-prism-b10777` (already on this Mac, reused as-is)
  loads it with Metal: `--list-devices` reports `MTL0: Apple M2`, `-ngl 99` offloads.
- Measured via that server on 2026-12-24 (server-returned timings, two runs):
  prompt processing 45.6 / 41.7 tok/s; decode 20.0 / 20.7 tok/s; streamed TTFT 0.31 s
  warm (21 chunks, 76 chars in 1.16 s total). Server RSS 593–703 MB, footprint
  445–594 MB during/after generation (inference memory, reported separately).
- Stock `llama-cli` (prism build) hung at 98% CPU during model load for ~9 minutes with
  4.8 MB RSS and was terminated; the server path is the working one. No duplicate model
  was downloaded; no OpenCode configuration was modified.
- Qwen: `~/Models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-partial/` contains only
  `00001-of-00002.gguf` (14 GB) — part 2 is absent, so the split model cannot load.
  The 73 MB DavidAU Qwen3-4B cache entry is likewise incomplete. BLOCKED on the missing
  shards; no download attempted.
- Simultaneous-load guard: direct GGUF worker refuses a second worker while one runs
  (RunnerCheck). Loopback-server concurrency is the server's slot limit (`-np 1` used).

### Memory (non-inference target < 100 MB)

Historical measured baseline (2026-12-23, same machine): idle 86.6 MB RSS / 43 MB
physical footprint, 0.0% CPU, no helper resident; launch transient ≈127 MB RSS.

2026-12-24 sampler (RSS only, 15 s interval, test-profile build, 11 relaunches during
GUI automation — samplesPerPid in raw log): 101 samples over 25.2 min, RSS range
7.6–158.6 MB, median 73.2 MB. Launch transients dominate the maxima; backgrounded/
compressed samples fall as low as 7.6 MB RSS, which is not physical footprint and is not
presented as such. No helper processes were resident in any idle sample.

| Scenario | Result |
|---|---|
| Cold launch | PASS (transient ≈127 MB RSS, settles) |
| Idle | PASS (43 MB footprint historical; 2026-12-24 RSS median 73 MB under memory pressure from other apps) |
| Active conversation / streaming | PASS (code) — helpers run per-operation and exit |
| Large conversation history | PASS (physical) — 50-message/4 MiB bounded page renders |
| Multiple windows | UNTESTED |
| Search / project ops | PASS (code) — bounded queries |
| Post-inference cleanup | PASS for app helpers (none resident); llama-server stays resident by design and is reported under inference |

### Stability and security

- 60-minute single-instance soak: **FAIL as specified / INCOMPLETE**. The sampler ran
  25.2 minutes across repeated test relaunches (101 samples); no instance crashed
  (all terminations were deliberate test kills, plus one clean exit during automated
  keystroke tests). A dedicated unattended 60-minute run remains open.
- Provider failure: PASS (code) — dead loopback port surfaces `errorText`; draft is
  discardable (new RunnerCheck case).
- Malformed provider responses: PASS (code) — oversize/fragmented/Unicode stream tests
  in existing suites; unknown ops and credential mismatches rejected before launch.
- Encrypted backup/restore: PASS (code) — vault suites incl. kill-during-staging probes
  (historical).
- No credentials were printed or stored by this run; test builds used injected keys and
  a disposable profile in the system temp directory (since removed).

### Engineering verification (2026-12-24, final tree)

- `cargo fmt --check` — PASS
- `cargo clippy --locked --all-targets -- -D warnings` — PASS
- `cargo test --locked` — PASS (34 Rust tests incl. 1 ignored profile, 16 core)
- `sh scripts/mac.sh` — PASS (bundle, signing, Swift runner integration incl. new
  rename + dead-provider cases)
- `sh scripts/verify.sh` — PASS

Final commit: see PR #1 comments / git log on `dev/headless-core` (this report is
committed with the change set it describes; the SHA is recorded in the PR update).

### Remaining blockers (explicit)

1. Qwen model shards incomplete on disk (see above).
2. Hands-on verification reserved by directive for one approved final physical session:
   sidebar drag-resize persistence feel, top-bar pixel blend, VoiceOver pass,
   multi-window behaviour, light-mode recheck after toolbar change.
3. Updater/distribution signing — blocked on identity + release approval.
4. Slash commands, mentions, prompt history, notifications, MCP/plugins — missing or
   out of scope per reports/requirements.md; not defects against the current product scope.

### Consolidated session at `d437fea` (2026-12-25)

One launch session against a disposable test-profile vault seeded with a genuine
Bonsai (Metal) turn via the CLI helper:

- Dark appearance renders the Obsidian Precision layout: breadcrumb title bar
  (`personal / Welcome chat`) with no contrasting strip, model chip top-right,
  sidebar with New conversation / Commands ⌘K / Workspaces, seamless surfaces.
- Command palette opens on launch state with search field, workspace list and
  `↑↓ Navigate · ↵ Open · Esc Close` hints (screenshot inspected).
- Seeded genuine Bonsai reply ("Hello!") renders in the timeline with MARS
  attribution and Copy action.
- Model selector popover renders correctly (search field, Favorites, Star
  current, provider picker, loopback port field, recents, Fetch models) —
  it opened during the session; closing it and capturing light appearance were
  **not** completed because automated keystrokes proved unreliable in the
  current desktop state (focus went to the popover instead of the composer).
  In-app send/stop at this head therefore remain UNVERIFIED physically;
  the identical flows are covered by RunnerCheck and the CLI-seeded turn.
- Memory at this head (test-profile build): idle footprint 47 MB / RSS 52.5 MB;
  after interaction (popover open) footprint 94 MB / RSS 72.4 MB. Non-inference
  target <100 MB met in both samples; the 94 MB sample is post-interaction,
  not idle, and is not presented as idle.

Light appearance at this head: UNVERIFIED physically (tokens are code-verified
against the design spec; hosted view captures exist in CI history from `b999a3c`).

### Update 2026-12-25 (provider-error release)

Additional fixes verified headlessly at the new head: provider failures now surface
actionable messages (connect/auth/not-found/rate-limit with Retry-After/server/
protocol) instead of bare `Network`/`Http(401)` debug strings — reproduced before
(`Request failed: Network`) and after (`Request failed: Could not connect. Check
that the provider or local server is running and reachable.`). One further in-app
send attempt at this head did not reach the composer (vault timeline unchanged);
native-composer send/stop at HEAD remain UNVERIFIED physically and are covered by
RunnerCheck + CLI-seeded genuine Bonsai turns instead.

### Primary gate closed 2026-12-25 (native composer, genuine Bonsai)

Boundary trace established first failure was at the native composer boundary
(runtime → discovery → direct → Rust adapter → orchestration all verified
sequentially against the existing Bonsai llama-server on loopback). Root causes:
palette/popover dismissal never returned keyboard focus to the composer, and
the composer/send controls had no accessibility identifiers for deterministic
automation. Fixed focus restoration (`onChange` of palette/model popover) and
added identifiers (`mars.composer`, `mars.send`, `mars.stop`).

A deterministic hosted-workspace test now exercises the real composer handler:
RunnerCheck primes state in `onAppear` (test-only probe), submits through
`sendFromComposer()`, and asserts the genuine fixture reply, composer clearing
and persistence. Full protocol replay passes including request-count assertions.

Physical attempt with the AX identifiers then succeeded: focused
`mars.composer`, typed, pressed `mars.send`; the vault gained the user turn and
the genuine Bonsai haiku reply (ids 3–4). App footprint after the session:
44 MB. This closes the primary acceptance gate at this head.

## Physical UI acceptance

Installed build launched and screenshotted on this Mac (2026-12-29):

- Chat/sidebar (earlier screenshots): hierarchy, one-line labels, borderless
  search, minimal composer verified visually.
- Welcome: "How can I help, Bunny?" verified.
- Contextual error row (Retry/Change model/Details) verified on a real draft.
- Terminal: PTY page exercised on the installed build — live zsh prompt
  rendered, typed input echoed by the shell ("Running" state shown);
  screenshot /tmp/mars-term6.png (build 8be1ce2).

Not physically exercised this pass: streaming/cancellation against a live
provider, all four text sizes × light/dark matrix, 920×620 and 1280×840
resizes, compact sidebar toggle cycle, VoiceOver pass. Recorded as UNTESTED,
not passed.

### Installed ARM64 build e4cc55a · 29 December 2026

- Opened Dictate in Chat. The language control displayed English (India) after the locale fix. Insert started disabled. Entering a synthetic transcript enabled Insert, which placed the text in the unsent composer. Cleared the draft and verified that Send disabled again. No audio was recorded or message sent.
- Started a zsh tab in the temporary folder. Entered `echo $((123 * 456))` and observed 56088 and a new prompt. Searching for the result showed navigation controls. A deliberately absent query displayed No match. Cleared search, closed the tab, confirmed termination and observed the empty terminal screen.
- Returning to Chat timed out in Computer Use once. A subsequent accessibility read confirmed the Chat composer with Send disabled. The source of the delay is unresolved.
- On predecessor 3a6ffdf, entering a synthetic assistant name and 17-character body enabled Save and Use on next send. Done prompted to discard unsaved changes. Discard returned to Marsian without storing the assistant.
