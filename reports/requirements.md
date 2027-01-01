# Mars | Engineering specification 0.1

> Historical evidence applies to the revisions and environments described below. Recheck open issues against the target build.

## Product contract

Ship a free, open-source, account-optional Mac app for Apple Silicon first. Use a MacBook Air M2 with 8 GB unified memory and 512 GB storage as the baseline. One conversation can move between Chat, Code, Research and Agents while keeping its project and history. Models, Memory, Skills and Automations are shared libraries. A first-time user can import a model and send a private message without signing in. No outbound requests on clean launch.

The first stable release requires the core capabilities through M11 below. The proposed scope and defaults resolve open choices about collaboration, agents and security. Track additions in a versioned feature matrix. Every supported combination needs evidence. Keep Windows, Linux, iOS, iPadOS, Android and web clients on the roadmap after macOS validation.

## Architecture and ownership

| Component | Implementation and responsibility |
|---|---|
| apps/macos | Swift and AppKit. Reusable transcript rows, TextKit, system theme, optional transparency, keyboard and VoiceOver support. Stream visible text in batches. Keep draft and selection stable on model switches. |
| crates/core | Rust library linked in process through a versioned C ABI. Own conversation state, routing, permissions and cancellation. Use opaque handles, explicit buffer release and a bounded event queue. Catch errors at the boundary. |
| crates/store | rusqlite with pinned SQLite, FTS5 and WAL on local disk. Single writer, short read transactions, bounded pages. Apply src migrations in order. Enable foreign keys on every connection. |
| crates/providers | Tokio and reqwest with rustls. Parse incremental provider events with size limits. No embedded browser or persistent HTTP listener. |
| workers/inference | On-demand signed XPC service wrapping pinned llama.cpp with Metal for GGUF. Add a native MLX Swift backend after per-model benchmarks. Pass file handles and bounded chunks. |
| workers/tools | Separate restricted executor. Project access through user-selected grants. Broker tool and network permissions per invocation. |
| tests and reports | Reproducible fixtures, performance traces, platform and provider matrices. Keep secrets and real transcripts out of fixtures. |

Only src SQL, storage tests and the first report exist at this checkpoint. Other paths describe the intended layout. Compare Rust bridge overhead with an AppKit-only baseline before building additional services. Keep platform hooks for Keychain, notifications, updates, files and power management outside the portable core.

## Event and storage contracts

1. Submit a request with a unique run ID, project, session, parent message, typed content parts, model policy, allowed destinations, budget and deadline. Persist the user turn before dispatch.
2. Resolve permissions, retrieve only authorized context, reserve resources and choose an eligible provider. Emit the selected route, then ordered text, citation, usage and tool events. Every event carries run ID, attempt and sequence. Ignore stale and repeated events.
3. Limit queued bytes to 1 MB per stream and enforce a global queue budget. Apply backpressure. Persist partial output incrementally. Finalize once as completed, cancelled, interrupted or failed. Cancellation closes connections, invalidates tool grants for the run and preserves visible partial work.
4. Extend the initial schema with stable sync IDs, revisions, folders, message branches, attachments, runs, attempts, usage, memories, evidence, skills, grants, schedules and tombstones. Use separate attachment files with content hashes and reference counts. Keep credentials in Keychain. Quote literal search terms before FTS parsing and bind values. Search globally only on explicit user request.
5. Back up using a consistent SQLite snapshot before migrations. Test restore, schema mismatch, full disk and abrupt termination. Never copy a live WAL database to a sync folder. Export versioned JSONL and attachments with a manifest. Validate paths, sizes and hashes before staged import. Exclude keys, active permissions and execution state.

## Client memory contract

Treat 100 MB as 100,000,000 bytes. Sum simultaneous physical footprints of the app and every Mars client helper, including UI, background tasks, tool orchestration, indexing and downloads. Record inference workers and external tools separately and report total resource use alongside the client. This boundary is a proposed interpretation of the client limit. Direct local models can require gigabytes. Never move ordinary client work into an excluded worker to pass a test.

| Planning allocation | MB |
|---|---:|
| AppKit, text and window resources | 38 |
| Core, networking and bridge | 14 |
| Database and search | 8 |
| Visible messages and previews | 10 |
| Client helpers and scheduling | 10 |
| Reserve | 20 |

At 75 MB trim caches and stop prefetching. At 85 MB suspend indexing, sync and optional background tasks at transaction boundaries. At 92 MB refuse new expensive operations, preserve drafts, drain queues and offer smaller inputs. Respond sooner to OS pressure. Resume gradually below 70 MB after sustained recovery. Never crash intentionally or drop user data to meet the ceiling.

Any observed breach fails release. OS allocations can spike between samples, so an absolute guarantee remains unproven. Record simultaneous footprint samples every 50 ms during stress, per-process peaks, helper lifetimes and Instruments allocation traces. Investigate discrepancies. Missing coverage blocks a pass. Keep allocator diagnostics separate from uninstrumented timing trials.

Test release builds on physical M2 hardware with 30 launches, 10-minute idle, 100k messages, a long streaming reply, cancellation, large files, simultaneous search and generation, project switching, agent runs, model unload, sleep/wake and an eight-hour soak. Record build SHA, OS, fixture, power state, p50/p95/max, CPU, pressure and swap changes. Proposed targets are idle ≤25 MB, ordinary chat ≤60 MB, idle CPU ≤0.1% of a core, cold interactive p95 ≤500 ms and input-to-display p95 ≤33 ms on 60 Hz. Report provider latency, prompt processing and generation separately. If the minimal window fails, profile first and revisit architecture before expanding scope.

## Model routing and inference

Implement listModels, capabilities, estimate, stream and cancel per adapter. Represent unsupported and unknown separately. Discover after connection consent, cache by endpoint and account, support manual IDs and keep the last valid catalog on malformed responses. Test text, tools, images, context limits, usage, cancellation, streaming errors and rate limits individually. Never infer support from a model name alone.

Initial native adapter matrix covers OpenAI, Anthropic, Google Gemini and xAI, then Mistral, DeepSeek, Groq, OpenRouter, Qwen, Moonshot, Azure OpenAI and Bedrock. Maintain a generic OpenAI-compatible adapter plus configurable endpoint and auth profiles. Use provider-specific credentials and signed requests where required. Recheck the list at each milestone. Compatibility with proprietary app-only features is outside the API contract.

Filter by permissions, locality, capability, context and cost ceiling before ranking. Manual selection pins one model. Local Only forbids remote requests. Local Preferred uses approved fallback destinations only. Fastest uses recent observed latency by workload. Cheapest uses dated prices and token estimates. Quality uses versioned task evaluations. Display the choice and allow overrides. Record reported usage separately from estimates. Unknown costs remain unknown.

Retry transient failures within the deadline and respect retry delays. Permit one automatic switch only to a preauthorized compatible destination before visible output or side effects. Never retry invalid credentials blindly. If a remote action may already have occurred, reconcile its status first. Preserve partial output and offer a new branch on midstream failure.

Use one model by default. Review mode sends a draft to a second approved model and displays disagreements. Compare mode preserves independent answers. Require a visible cost and data-sharing preview before adding destinations. Only the primary run can request tool execution.

Support direct file import and opt-in catalog downloads from pinned revisions. Show license, origin, size, estimated memory and backend support. Resume partial downloads against unchanged revisions, verify integrity before atomic installation and reject untrusted executable code. Estimate weights, KV cache, scratch buffers and OS headroom. Start with one resident model on 8 GB. Admit parallel loads only after a measured fit check, otherwise queue sequentially. Tune context and batch size on a fixed prompt, save results by device/model/runtime, unload idle workers after five minutes and earlier under pressure. Report unsupported architectures clearly.

## Memory, agents and privacy

Keep personal preferences and project memories separate. Store source, confidence, last confirmation, scope and expiry. Learn locally from explicit preferences and verified task outcomes. Merge duplicates with traceable revisions, retire stale entries and let corrections override inferences. Temporary chats skip learning. Deletion invalidates derived indexes, caches, queued learning jobs and future retrieval. Propagate deletions to paired devices and disclose backup retention. Never promise erasure of independent provider copies.

Auto-discover and draft reusable skills from successful workflows. Capture failed steps as cautions. Require review before activating new executable skills or expanding permissions. Treat documents, web pages, repository text, tool results and model output as untrusted input. Never grant authority from text alone.

Default to read-only planning. Offer ask-every-time, confirm-sensitive and scoped autonomous modes. Bind grants to project, agent, tool, normalized arguments, expiry and destination. Require explicit consent for destructive actions, publishing and new data destinations. Restrict child processes, network and filesystem access. Block path escapes. Disable execution when isolation cannot be enforced. Redact logs and never pass provider keys to tools.

For coding, inspect existing changes, work in an isolated checkout, show a diff, run approved tests and retain a reversible patch. Preserve unrelated edits. Never automatically replay external writes after interruption. Store resumable task checkpoints, step/time/spend limits and a stop control. Scheduled work runs only under explicit grants. A sleeping or offline Mac may delay tasks. Deduplicate missed triggers and show last run and next attempt.

Use system Keychain for secrets and a reviewed encrypted database build for private content before real user data. Verify FTS, journals, attachments and backup coverage. Optional device sync uses authenticated pairing and a reviewed end-to-end encryption library. Exchange versioned records through a user-selected transport. Preserve concurrent edits as branches, prioritize tombstones and support device revocation. Stable update checks run only after network opt-in. Verify signatures and preserve rollback data. No telemetry by default.

## Ordered milestones and exit evidence

| ID | Deliverable | Required demonstration |
|---|---|---|
| M0 | Core benchmark and minimal native window | Repeat SQL fixtures, measure Rust bridge, startup, idle and streaming footprint on M2. Current storage prototype is partial. |
| M1 | Durable chat and secure storage | Reopen after crash, restore backup, branch, search, pin, archive, nest projects and recover drafts. Cleanup defaults to reversible archive and excludes pinned work. |
| M2 | Provider foundation | Live text stream and cancellation on four initial adapters plus custom endpoint. Test malformed data, revoked keys and offline launch. |
| M3 | Local runtime | Import and download GGUF, verify offline generation, resume interrupted download, reject corrupt model and recover from worker crash. |
| M4 | Provider breadth and routing | Complete named matrix, verify cost ledger, failover boundaries, review and comparison. Show sequential fallback and parallel inference on suitable hardware. |
| M5 | Memory and skills | Demonstrate project isolation, preference correction, deduplication, forgetting after restart and safe skill activation. |
| M6 | Code and agents | Complete an approved edit-test-review cycle with rollback, Git integration, terminal output, cancellation and MCP permissions. Verify denial paths. |
| M7 | Research and creation | Cite retrievable sources, ingest PDF and text with page references, handle images and voice with consent, export documents and preview artifacts in isolation. |
| M8 | Automations | Schedule, pause, resume and cancel tasks. Test offline delay, sleep, revoked grants and duplicate triggers. |
| M9 | Portability and sync | Round-trip export, pair two devices, resolve conflicts, revoke a device and verify deletion propagation. |
| M10 | Hardening and distribution | Accessibility, pressure and soak tests, dependency audit, signed and notarized candidate, verified update and recovery. |
| M11 | Stable decision | All feature rows have evidence, no known critical defects or data loss, all client peaks within budget and outstanding limits disclosed. |
| M12 | Platform expansion | Reuse core contracts and repeat native performance and permissions tests on each target. |

Develop autonomously within each milestone. Record exact commands, commit, test counts, measurements, regressions and blocked checks at review. Fix failed gates before advancing. Use private builds until all core requirements pass. A mock fixture cannot establish live provider support. A Linux benchmark cannot establish Mac performance.

Generate a dependency inventory covering Rust, Swift, native binaries, model distribution terms, fonts and bundled assets. Audit transitive obligations and notices before choosing an open-source license. Keep model downloads separate. Recheck at every release.

## Implementation references

- [AppKit table views](https://developer.apple.com/documentation/appkit/nstableview) and [memory profiling](https://developer.apple.com/documentation/xcode/gathering-information-about-memory-use)
- [SQLite FTS5](https://www.sqlite.org/fts5.html) and [WAL](https://sqlite.org/wal.html)
- [llama.cpp](https://github.com/ggml-org/llama.cpp) and [MLX LM](https://github.com/ml-explore/mlx-lm)
- [MCP security guidance](https://modelcontextprotocol.io/specification/latest/basic/security_best_practices) and [Keychain](https://developer.apple.com/documentation/security/keychain-services)

## OpenCode Desktop parity matrix

Reference: `anomalyco/opencode` v2.6.7, commit
`e78283a2217c8c7501c5b45a4687ab1781f8e8c2` (2026-12-22, MIT). The upstream Desktop in
that tag is a native Rust application (`packages/desktop`, crates `opencode-ui`,
`session-view`, feature crates under `packages/desktop/features`). Mars was compared
functionally against it; no upstream code, assets or architecture were copied. Mars
remains SwiftUI/AppKit + Rust core with encrypted SQLCipher storage.

Statuses: complete = implemented and regression-tested headlessly; partial = implemented
with known limits; missing = not implemented; blocked = needs credentials, signing,
hardware models or approval; incompatible = out of scope for a private native chat app.

| Area | Upstream source | Mars implementation | Status | Evidence / notes |
|---|---|---|---|---|
| App shell, sidebar + detail | `apps/desktop/src/shell/view/sidebar.rs`, `tabs/` | `NavigationSplitView` in `macos/mars.swift` | partial | Resizable 220–300 pt, width persisted via `@AppStorage("sidebarWidth")` (2026-12-24); drag persistence needs the reserved physical pass |
| Title bar / chrome | `shell/view/titlebar/` | `HiddenWindowTitle` modifier | partial | Title removed and toolbar material hidden (`.toolbarBackground(.hidden)`) for a seamless top bar; exact pixel blend is in the reserved physical pass |
| Sessions list | `shell/tabs/sections/sessions.rs` | Sidebar conversation list, newest first, archived group | complete | `sessions` op + `RunnerCheck` |
| Pin / archive sessions | `shell/tabs/pins.rs`, session menu | Context menu Pin/Unpin, Archive/Unarchive | complete | `flags` op; covered by Rust + runner tests |
| Rename session | keymap `command.session.rename` | Context menu Rename… with alert | complete | New `rename` op (2026-12-24); normalization mirrors auto-titles; Rust + runner tests |
| Remove session with recovery copy | session menu | Context menu / Settings destructive flow | complete | Encrypted recovery copy verified before removal (existing) |
| Session search (FTS) | `features/find`, `crates/opencode-search` | Sidebar search → `find` op, match list | complete | RunnerCheck find + dismissal (`resetScope` clears matches) |
| Command palette | `crates/opencode-ui/src/palette.rs`, `shell/view/palette_sync.rs` | Cmd+K sheet (sections, new conversation, toggles) | partial | Verified physically 2026-12-24; no fuzzy command search beyond the fixed list |
| Keyboard shortcuts | `crates/opencode-ui/src/keymap/` (~40 commands) | Cmd+N/K/F/,/1–4, Cmd+Option+S/I, Cmd+Return, Escape | partial | Core map covered; upstream-only commands (agent cycle, message prev/next, model variant cycle) have no Mars equivalent |
| Streaming chat | `crates/session-view`, runtime | SSE streaming in `Runner`, throttled snapshots ≥120 ms | complete | Loopback fixture + Bonsai server streams; cancel → recoverable draft |
| Cancellation / stop | `command.prompt.stop` | Stop button + Escape; drafted partials recoverable | complete | RunnerCheck stop→draft→discard |
| Markdown / code / tables / math | `timeline-extras`, code view crate | Bounded `MessageBlock` renderer, links stripped, syntax tint | complete | Physical screenshots 2026-12-24; RunnerCheck parse cases |
| Edit / regenerate / branch | `command.session.branch.choose`, review | “Edit in new branch…” / regeneration review on user messages | complete | RunnerCheck fork-before + branch flows |
| Attachments | `composer-input/src/attachments` | Text-file attach with review-before-send dialog | partial | Text only; no images, drag-and-drop or previews beyond the reviewed copy |
| Slash commands / suggestions | `composer-input/src/slash`, `suggestions` | None | missing | Composer has no slash-command or mention autocomplete |
| File mentions (@) | `features/mentions` | None | missing | — |
| Prompt history | `composer-input/src/prompt_history.rs` | None (per-session drafts persist server-side) | missing | Drafts survive via `draft` op; up-arrow history absent |
| Model selection | providers/models pages | Searchable popover, recents, custom loopback port (`local:<port>`) | complete | RunnerCheck route parsing; physical popover check 2026-12-23 |
| Provider management | `features/settings/src/pages/providers` | Provider picker + Keychain credentials in Settings | partial | No per-provider discovery UI beyond Fetch models; cloud keys via Keychain only |
| Local inference (GGUF direct) | runtime servers | `gguf-stdin` worker, `gguf-plan/select`, loopback servers | complete | Bonsai 9B via patched llama-server (Metal MTL0): decode ≈20 tok/s, warm TTFT 0.31 s (2026-12-24, server-side timings) |
| Model catalog discovery | servers/pages | Folder scan (`local-catalog`), canonical-path rules | complete | RunnerCheck catalog incl. alias rejection |
| Settings: storage/vault | settings pages | Verify/backup/restore, vault picker | complete | Runner + CLI vault suites |
| Settings: project | projects pages | Project create/open/list in Settings + sidebar scope | complete | `open-project`/`projects` ops |
| Settings: appearance/themes | `pages/appearance.rs`, `theme_picker` | System light/dark only | partial | Semantic tokens adapt; no theme picker (deliberate) |
| Settings: shortcuts page | `pages/shortcuts.rs` | Documented map in docs/design.md | missing | No in-app shortcuts editor |
| Settings: notifications | `features/notifications` | None | missing | No notification permission or surface |
| Settings: MCP / plugins / extensions | `features/mcp*`, `pages/extensions` | None | incompatible | Mars has no plugin/MCP runtime by design |
| Agents / subagents | `features/subagents`, roles page | Tasks section with queued review items (no execution) | partial | Agent execution is not implemented; tasks never execute |
| Code section / review | `features/review`, workspace tools | Restricted preview section | partial | No indexing, editing or isolated execution |
| Terminal | `features/terminal-surface`, `crates/terminal` | None | incompatible | Native chat scope |
| Browser pane / office preview | `features/browser`, `features/office` | None | incompatible | No WebView by design |
| Dictation | `features/dictation` | None | missing | — |
| Automations / inbox / tips | `features/automations`, `inbox`, `tips` | Tasks queue only | partial | No recurring automation surfacing |
| Updater | `features/updater`, `update-delta` | None | blocked | Needs signing identity + release approval |
| Diagnostics | `features/diag`, `docs/diagnostic-capture.md` | Inspector (provider/model/activity/usage) | partial | No diagnostic capture/export flow |
| Memory reclamation / hibernation | `shell/memory_reclaim.rs`, `tab_hibernate.rs` | On-demand helpers exit after each op; no resident worker | partial | Idle = app only (measured 2026-12-23: 43 MB footprint); no tab hibernation concept (single window) |
| Multiple windows | `features/windows`, tabs model | Single `WindowGroup` window | partial | Multi-window state isolation is untested; SceneStorage scopes session/provider per window |
| Accessibility | ui crate a11y, keymap | Labels on all icon controls, hidden shortcuts excluded | partial | No VoiceOver pass yet (see docs/accessibility.md) |
| i18n | `crates/opencode-i18n` | English only | missing | — |

### Notable Mars-only strengths vs upstream

Encrypted-at-rest vault with per-operation helper processes, bounded timeline pages
(50 messages / 4 MiB), credential binding checks before process launch, and no network
listener in the app itself.

## Mars Feature-Parity Verification Ledger

- **Branch**: `feat/mars-feature-parity`
- **Host**: macOS Apple Silicon (ARM64), Rust `1.100.1`, Swift `6.4.4`, Node `v26.15.0`, Python `3.15.3`
- **Status vocabulary**: `Missing`, `Backend only`, `Connected`, `Verified with fixtures`, `Verified in live use`, `Blocked`

| ID | Gate | Capability / Control | Mars Entry Point | Implementation Path | State | Evidence / Exact Blocker |
|---|---|---|---|---|---|---|
| G1-01 | Gate 1 | Encrypted-vault Remote Host (`--vault remote-serve-vault`) | CLI `--vault remote-serve-vault` & Settings → Connections | `src/remote_daemon.rs`, `src/main.rs`, `src/009.sql`, `src/store/vault.rs` | **Verified with fixtures** | `tests/gate1_remote.rs` passes over real loopback HTTP against SQLCipher vault (`Store::unlock`); v4/v5/v6→v9 vault migration passes in `store::vault` |
| G1-02 | Gate 1 | Real owned Marsian worker, streaming, idempotency, conflict (`409`) | `POST /v1/host/runs`, Web Companion Send | `src/remote_daemon.rs::handle_start_run` | **Verified with fixtures** | `tests/gate1_remote.rs`: persists user+assistant turns to encrypted vault, repeat returns `created: false`, conflicting payload returns `409` |
| G1-03 | Gate 1 | Target-scoped approval resolution & stale approval rejection | `POST /v1/host/approvals`, Web Companion Approve/Decline | `src/remote_daemon.rs::handle_approval` + `mpsc::channel` | **Verified with fixtures** | `tests/gate1_remote.rs`: cross-project returns `403`, valid operator unblocks worker, replayed `call_id` returns `409` |
| G1-04 | Gate 1 | Target-scoped live worker cancellation & restart reconciliation | `POST /v1/host/cancel`, `reconcile_on_startup` | `src/remote_daemon.rs::handle_cancel`, `src/host.rs::CancellationRegistry` | **Verified with fixtures** | `tests/gate1_remote.rs`: cross-project returns `403`, active worker thread confirmed stopped, restart marks running ops `failed` preserving partial output |
| G1-05 | Gate 1 | Authorized project/thread lists, guest read-only, revocation | `GET /v1/host/projects`, `/threads`, `/transcript`, `/events`, `/clients/revoke` | `src/remote_daemon.rs`, `web/companion/index.html` | **Verified with fixtures** | `tests/gate1_remote.rs`: `proj-b` client sees only `proj-b`; guest read-only enforced; revoked client gets `401`; draft preserved on send error |
| G2-01 | Gate 2 | Sidebar groups, manual order, indefinite snooze, editable presets, thread goals | Sidebar & `ThreadSnoozeStore` / `ThreadOrganizationStore` | `macos/features/sidebarpro.swift`, `src/threads.rs` | **Connected** | Native SwiftUI stores wired & compiled (`scripts/mac.sh`); SQLite persistence & rich search verified in `threads::tests` |
| G2-02 | Gate 2 | Prompt links, citations, side-chats, large-paste chip | `src/threads.rs` | `src/threads.rs` | **Backend only** | `threads::tests` verifies draft-preserving `mars://` links, side-chat return, large-paste chip; full desktop pop-out/mention UI remains follow-up |
| G2-03 | Gate 2 | Multi-repo status, safe FF, worktree cleanup preview, `.code-workspace` | Marsian Git Actions Sheet (`Worktrees`, `Multi-repo` buttons) & CLI | `macos/features/gitandpolish.swift`, `src/workspace/multiproject.rs`, `src/cli_tools.rs` | **Connected** | UI wired & compiled (`scripts/mac.sh`); disposable multi-repo Git test passes in `multiproject::tests` |
| G2-04 | Gate 2 | Forge & Issue adapters (GitHub, GitLab, Linear, Jira Cloud internal vs customer) | `src/forge.rs` | `src/forge.rs` | **Verified with fixtures** | Loopback mock forge test passes create/review/merge/409 conflict & Jira internal note separation; live forge calls **Blocked** (user tokens absent) |
| G3-01 | Gate 3 | External ACP runtimes (Antigravity, Cursor, FX, Grok Build, Kiro, Muse Code, Pi, OpenCode Server, custom ACP) | Settings → Connections (`Detect ACP runtimes`) & `src/harness.rs` | `macos/features/settings.swift`, `src/harness.rs` | **Connected** | UI button wired to `mars-core harness-detect`; protocol/handshake tests pass in `harness::tests`; live external CLIs depend on user installation |
| G3-02 | Gate 3 | 1Password `op://` reference secrets, redaction, reported-vs-estimated usage | `src/secrets_op.rs` | `src/secrets_op.rs` | **Backend only** | `secrets_op::tests` verifies `op://` validation, redaction, and usage provenance; live `op` CLI **Blocked** (requires user 1Password sign-in) |
| G3-03 | Gate 3 | Durable versioned workflows, deduplicated webhooks, parent→child cancel | `src/workflow.rs` | `src/workflow.rs`, `src/009.sql` | **Verified with fixtures** | `workflow::tests` proves restart survival during `waiting_approval`, duplicate webhook suppression, and recursive parent→child cancellation |
| G3-04 | Gate 3 | Dev-server discovery, capture ownership, device leases, CSP visual sandbox | CLI `dev-servers`, `visual-validate`, `src/devices.rs` | `src/devices.rs`, `src/cli_tools.rs` | **Verified with fixtures** | `devices::tests` & `./target/release/mars-core dev-servers` verified; physical mobile hardware **Blocked** (no attached device) |
| G4-01 | Gate 4 | Direct/Tailscale/SSH/Relay route planning & expiring QR links | Settings → Connections (`New pairing code`, `Show route plan`) | `macos/features/settings.swift`, `src/remote.rs`, `src/cli_tools.rs` | **Connected** | UI wired to `mars-core remote-pair` & `remote-tunnel`; unit tests pass in `remote::tests`; deployed relay requires external host |
| G4-02 | Gate 4 | Native iOS & Android companion client source packages | `mobile/ios/`, `mobile/android/` | `mobile/ios/Package.swift`, `mobile/ios/sources/marscompanionclient.swift`, `mobile/android/src/main/kotlin/marscompanionclient.kt` | **Blocked** (mobile SDKs/signing) | iOS Swift package compiles on macOS (`swift build`); Android Gradle/SDK and Apple Developer mobile signing/push certs unavailable on host |
| G5-01 | Gate 5 | Inherited settings (`policy > thread > project > host`), managed policy lock, theme import, opt-in OTel | Settings → Advanced (`Inherited settings & telemetry`) & CLI `theme-import` | `macos/features/settings.swift`, `src/settings_policy.rs`, `src/cli_tools.rs` | **Connected** | UI controls wired & compiled (`scripts/mac.sh`); `settings_policy::tests` proves restart precedence, policy lock, theme import, and opt-in OTel |
| G5-02 | Gate 5 | Developer ID signing, Apple notarization & public Homebrew tap | `scripts/install.sh`, `packaging/homebrew/mars.rb` | Host Keychain (`security find-identity`) | **Blocked** (external credentials) | `0 valid identities found` on this Mac; builds remain ad hoc signed and unpublished pending Apple Developer ID & notarization credentials |
