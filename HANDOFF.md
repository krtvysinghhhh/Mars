# Handoff — Mars engineering session

Updated 2026-12-25 (takeover). Branch `dev/headless-core`, PR #1 (draft, never merge without approval).

## Current commit

- HEAD `d437fea` — "Add native reviewed code export, scoped memory editing, local discovery and task scheduling controls"
- Prior: `b999a3c` Obsidian Precision design application; `88aac6b` HTTPS gateways/attachment retention/vault retries; `a998e51` sidebar resize/conversation actions/onboarding/attachments; `558a368` parity + physical acceptance records; `e921b4d` seamless top bar/persistent sidebar width/rename/queued timeline loads; `83a1d31` rename op.
- Working tree clean at takeover; no stashes; fast-forwarded from `88aac6b` to `d437fea` (no local changes existed).

## Completed implementation (verified claims)

- Obsidian Precision tokens applied in `macos/Mars.swift` `DesignTokens`
  (workspace `#141313`/`#FFFFFF`, sidebar `#191819`/`#F7F3F2`, reading column 720 pt,
  composer 680 pt), semantic success/warning/error, increased-contrast border variant.
- Workspace navigation (Chat/Local/Memory/Research/Tasks/Code/Downloads/Settings),
  comma​nd palette with filtering, searchable model selector + favorites/recents,
  loopback `local:<port>` routes, explicit HTTPS gateways.
- Composer autocomplete connected to file review, history and model controls;
  multi-file text attachments with review-before-send; failed attachments retained.
- Reviewed code export (save-new-only), scoped memory editing rows, editable project
  memory, task scheduling/priority exposed; automatic execution remains disabled.
- Local GGUF/llama-cli discovery in Settings (canonical-path walker, alias rejection).
- Sidebar drag resize with persisted width; conversation pin/archive/rename/export/remove.
- Bounded timeline (50 msgs/4 MiB), markdown/code/table/math rendering, links stripped.
- Bonsai 9B verified on Metal via pre-existing patched llama-server (2026-12-24):
  decode ≈20 tok/s, warm TTFT 0.31 s. Stock llama.cpp 1.1.1 rejects tensor type 143.
  Qwen 35B on disk is shard 1 of 2 only — blocked, do not re-download.

## Verification evidence

- Local (2026-12-24 at `558a368`): fmt, Clippy `-D warnings`, `cargo test`,
  `scripts/verify.sh`, `scripts/mac.sh` all pass; RunnerCheck covers streaming,
  cancel→draft, rename, dead-provider `errorText`, catalog alias rules.
- CI: `b999a3c` and earlier heads green on Ubuntu+macOS. For `d437fea` (runs
  51802754804 push / 51802760356 PR): Ubuntu passed; macOS jobs pending at takeover —
  recheck before claiming green. Earlier macOS failures at `558a368` were GitHub
  runner-capacity cancellations (never acquired), rerun passed.

## Unresolved defects / open gates

- 60-minute single-instance soak: incomplete (25.2 min sampled across relaunches).
- Physical pass pending for current build: sidebar drag feel, top-bar blend pixels,
  VoiceOver, multi-window isolation, light mode. Consolidate into one session.
- Missing per OPENCODE_PARITY_MATRIX.md: slash commands, @-mentions, prompt recall,
  image/PDF payloads, notifications, updater (blocked: signing), terminal/agent
  execution (deliberately disabled), MCP/plugins (out of scope by design).
- Instruments.app absent in this Xcode install; use `footprint`/`top`/samplers.

## Exact next engineering action

1. Re-run local gates (fmt/clippy/test/mac.sh/verify.sh) at `d437fea`.
2. Confirm macOS CI for `d437fea`; rerun only if capacity-cancelled.
3. Complete DESIGN_PARITY_MATRIX.md (15 design screens), AUDIT_REPORT.md, RELEASE_NOTES.md.
4. One consolidated physical acceptance session (build, launch once, screenshots vs
   design archive, Bonsai stream + cancel in-app, idle footprint).
5. Commit docs, push, verify CI, comment on PR #1. Do not merge or release.

## Update 2026-12-25 (takeover session)

- Local gates at `d437fea` re-run: fmt, Clippy `-D warnings`, `cargo test`
  (38 tests, 1 ignored), `sh scripts/mac.sh` — all pass.
- CI at `d437fea`: Ubuntu ✓ both runs; macOS push run ✓ (7m6s); PR macOS job
  pending at last check — recheck before claiming all-green.
- Added DESIGN_PARITY_MATRIX.md (15 Stitch screens), AUDIT_REPORT.md,
  RELEASE_NOTES.md. Consolidated physical session executed once (dark only;
  see PHYSICAL_ACCEPTANCE_REPORT.md appendix). Test processes cleaned up.
- Next action: confirm PR macOS CI, commit/push docs, comment PR #1. Light-mode
  and in-app-send physical checks at HEAD remain unverified (automation limits).

## Update 2026-12-25 (provider infrastructure)

- `Error::describe()` with connect/timeout distinction and Retry-After capture;
  chat/ask/models errors use it (prefixes preserved for draft handling).
  Python protocol test updated to the new actionable strings.
- New OpenAI-compatible providers: cerebras, nvidia, perplexity (routes + catalog
  URL tests; Swift cloud list + `csk-`/`nvapi-`/`pplx-` key hints).
- Message actions are now SF Symbol icon buttons (copy/branch/edit/regenerate)
  with tooltips; Settings model list has per-model Use actions.
- Verified: fmt, Clippy, cargo test (40 tests, 1 ignored), mac.sh, verify.sh.
- Physical: in-app send attempt at this head did not land (unverified, see
  PHYSICAL_ACCEPTANCE_REPORT.md). Next: CI on the new head, then PR #1 comment.

## Update 2026-12-25 (primary acceptance gate)

- Boundaries 1–6 verified sequentially against Bonsai loopback (process, health,
  discovery, direct completion, Rust `ask` adapter, chat orchestration + persistence).
- First failing boundary was native composer submission: palette/popover dismissal
  dropped keyboard focus; controls lacked accessibility identifiers. Fixed focus
  restoration and added `mars.composer`/`mars.send`/`mars.stop` identifiers.
- Deterministic hosted-workspace RunnerCheck case now submits through the real
  `sendFromComposer()` handler (probe consumed once in onAppear; scene-storage
  defaults aligned). Full mac.sh + verify.sh pass.
- Physical AX send succeeded at HEAD: genuine Bonsai haiku persisted via UI.
  Next: commit, CI, PR #1 comment. Remaining open: 60-min soak, light/VoiceOver/
  multi-window physical checks, Qwen shards, signing.
