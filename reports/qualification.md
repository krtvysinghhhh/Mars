# MARS development qualification · 28 December 2026

> Historical evidence applies to the revisions and environments described below. Recheck open issues against the target build.

**Development incomplete** on `dev/headless-core`. Start `cd8f828da2b7906043f21abd7595a9c7844c8cd2`. Application code through `162d813`. Measurements use the earlier instrumented build identified in M2 results (original M2 record unavailable). The [handoff](../docs/testing.md) contains operating instructions and the change log. A PASS applies only to the named gate.

| Gate | Status | Evidence and remaining action |
|---|---|---|
| Existing regression preservation | FAIL | [Results](regression.txt) show 98 Rust passes, four failures and one ignored. The same four failed before changes. Re-run both verification scripts on a host with loopback and sandbox support. |
| Provider authentication | BLOCKED | No authorized account test. Provide an approved route, Keychain slot, model, request count and provider-enforced cap in a network-enabled environment. Follow the [probe instructions](../docs/providers.md). |
| Provider streaming | BLOCKED | 31 provider tests pass locally. Run the authorized streaming and follow-up probe on each account and record request outcomes. |
| Cancellation and recovery | FAIL | Physical local cancellation succeeded. Stalled network read test failed at bind. Rerun transport, native and interrupted generation checks with loopback, then authorized live cancellation. |
| Context budgeting | PASS | Boundary, overflow, newest whole-pair selection, media and excerpt tests pass. Local estimates still need comparison with provider usage. |
| Multimodal routing | PASS | Four image payload formats and Claude-only PDF checks pass. Native offline tests verify image staging, PDF refusal on unsupported routes and malformed document rejection. Actual visual inference remains unverified. |
| Agent permissions | PASS | Positive and negative tests in src/agent/guard.rs cover reviewed reads, account changes, replaced folders, duplicate approval, project separation and invalid budgets. Run full agent transport tests before release. |
| Terminal isolation | FAIL | The macOS sandbox launcher returned 71 for the allowed echo command. Unrestricted fallback is forbidden. Rerun the entire executor suite on a Mac permitting nested profiles, including negative tests. |
| MCP interoperability | BLOCKED | In-process discovery, legacy negotiation, pagination, previews and header tests passed. Native HTTP tests could not bind. Run tests/mcp.py and runner fixtures, then verify trusted independent HTTP and sandboxed stdio servers. |
| Automation persistence | PASS | Twenty vault tests pass in each build, including concurrent claims, restart, encrypted backup and restore. A separate test covers expiry and single retry. Validate wake events interactively on a Mac. |
| Credential security | BLOCKED | Offline slot, rejection and redaction tests passed. Run the hosted disposable Keychain lifecycle and account switching checks. No live vault or Keychain modifications here. |
| ARM64 development build | PASS | Clean export, three arm64 binaries, strict deep ad hoc signature verification, disposable installer rotation and rollback, ZIP extraction and re-verification. No production identity. |
| CI | FAIL | Last observed [push](https://github.com/krtvysinghhhh/Mars/actions/runs/52062830283) and [PR](https://github.com/krtvysinghhhh/Mars/actions/runs/52062835551) failed on both systems. [Prototype](https://github.com/krtvysinghhhh/Mars/actions/runs/52062835557) passed. No new hosted job. Restore GitHub DNS and authenticated Git access, compare remote ancestry, push the reviewed branch and inspect Rust 1.88 logs. |
| Physical M2 validation | FAIL | Actual hardware (original M2 record unavailable) exercised SwiftUI and the CPU model. Vision OCR failed. Rerun with Vision support, loopback, window interaction and an authorized account. |
| 100 MB memory objective | FAIL | Simultaneous app and inference worker footprint exceeded 100,000,000 bytes. Optimize worker allocation and repeat measurements. Explicit owner acceptance of any remaining overage is required before qualification. |
| 60-minute soak | FAIL | Physical record (original M2 record unavailable) includes the failed fixture launch and the separate offline trial. Missing agent and MCP coverage and OCR failures prevent acceptance. |
| Release security review | BLOCKED | Findings below. Complete a fresh range-aware dependency audit and independent sandbox, credential, transport and retention review. |
| Production signing | BLOCKED | Needs owner authorization and a configured Developer ID identity. Review entitlements and hardened runtime on the qualified build. |
| Notarization | BLOCKED | Requires authorized signed output, Apple credentials and connectivity. Submit, staple and verify only with permission. |
| Publication authorization | BLOCKED | Explicit approval absent. Keep PR 1 in draft. No release, merge or external distribution. |

## Security review and limits

- Verified local changes include workspace parent pinning, single-link state files, bounded plugin transformations and directory enumeration, model sizing overflow protection, immutable review prompts, credential scope checks and durable model-turn reservations. Checksums detect inconsistency. They cannot authenticate the author of a plugin. Registry directory changes are still path-based. Keep registry ownership private.
- Server content, file contents and model requests are untrusted. Restrict approved workspaces and review every outbound result. A provider or remote MCP server can retain submitted input. A local inference executable runs with the operator's privileges. Select a trusted build and verify its origin separately. Encrypted history, review tasks and backups can retain sensitive prompts. Deleting a schedule preserves its run history.
- A server configuration pin cannot detect replacement of the program at an unchanged path. Recheck executable provenance. Verify DNS and egress restrictions under actual deployment conditions. The local tests establish neither complete network confinement nor resistance to every concurrent directory change.
- Git secret scanning is a heuristic. No dependency versions changed. Current advisory intelligence was unavailable in the offline environment. The repository's explicit OSV list check alone cannot resolve all affected ranges. Inspect Cargo.lock against an up-to-date advisory database before release.
- Run `sh scripts/verify.sh` and `sh scripts/mac.sh` without suppressing failures. On the restricted host, the independent suite runner continued after failures to collect coverage. SwiftUI snapshots use synthetic content and an isolated profile. No assertion was removed to create a green run.

## Development artifact

Clean export of `162d8135cc882a4d7423a19f3e2dbc14bdd1f3dd`. SHA-256 of Mars-development.zip is `51fd686fcc4dffa3c4a9c54ab71f3a951d6c9841b4bd865b1e709f92e19957c6`. It contains only the development app, with no local model. Verify after extraction in a nonsynced directory. The native script reached and passed its offline tests, then stopped at the HTTP fixture bind. The installer and archive checks ran independently. Light and dark offscreen captures completed at 920 × 620 and 1280 × 840. This verifies rendering in the harness only.

## Acceptance scorecard

### Obsidian Precision · 25 December 2026

The [design coverage table](opencode.md) tracks changes from 88aac6b. Native view captures are separate from device acceptance. Previous physical observations apply to earlier builds. No score increase is assigned for source changes alone. Outstanding gates include actual M2 window and keyboard checks, VoiceOver, memory pressure, real Qwen and Bonsai, authenticated cloud providers, execution isolation and extension security. The development bundle is ad hoc signed on hosted macOS. No deployment to an end-user Mac, Developer ID signature or notarization is claimed.

### Desktop development pass · 25 December 2026

See the [source comparison](opencode.md) and [test evidence](../docs/testing.md). The prior scores remain unchanged. No physical acceptance points were awarded.

- Implemented pending device testing — drag resizing, first-launch storage choices, Privacy & Storage, session actions, pinned and archived lists, multi-file text review, keyboard palette, shared provider editor, favorites and saved gateway selection.
- Partially implemented — provider capability detail, persistent preferences, model filtering, conversation management and connection errors. Live credentials and physical multi-window recovery remain unverified.
- Outstanding engineering — image and PDF ingestion, clipboard images, portable original files, account and OAuth flows, full settings coverage, isolated coding changes and rollback, agent execution, extension and MCP permissions, nested OpenCode audit and real-model validation.
- Device gate — run scripts/verify.sh and scripts/mac.sh locally. The latter builds target/Mars.app. No new installation on the user's Mac is confirmed. Keep PR 1 in draft.

### Prior record

Linux verification covers 72 automated checks, 28 release repeats and a separate encrypted profile. Hosted macOS and Ubuntu passed the routing and conversation update at 07b3e8f. Later native changes require their own CI evidence. See reports/macos.md for historical physical checks. The scores do not estimate percentage complete. Each named demonstrated gate earns 20 points. The final column lists the remaining gates, each worth 20. Missing or unverified gates earn zero. Run sh scripts/verify.sh and see docs/testing.md and docs/performance.md. All capabilities beyond the documented implementations remain outstanding.

| Area | /100 | Demonstrated | Open gates |
|---|---:|---|---|
| Core | 60 | Build, fragmented stream decoding, stalled cancellation | Full lifecycle supervision, measured resource enforcement |
| Providers | 20 | Synthetic HTTP round trip | Live matrix, discovery, advanced modalities, metering/fallback |
| Local inference | 40 | CPU generation, transfer fixtures | Catalog, accelerated execution, tuning |
| Conversations | 60 | Scoped history, branching/edit, fault recovery | Attachment portability, retention |
| Memory | 40 | Scoped update and expiry, restart revocation | Semantic retrieval, consolidation, learning |
| Mars Code | 20 | Restricted preview | Indexing, approved changes, isolated execution, integrations |
| Agents | 40 | Atomic priority scheduling, state recovery | Real executor, recurring approvals, multi-model roles |
| Research | 20 | Literal source excerpts | Web retrieval, PDF/media, verification, synthesis |
| macOS | 40 | SwiftUI build and signature, hosted Keychain round trip | Launch, interactions, physical validation |
| Security | 60 | Link denial, explicit local routing, encrypted storage with hosted Mac key handling | Sandbox, full audit |
| Performance | 40 | Linux memory sampling, query benchmark | Mac ceiling, UI latency, battery/thermal |
| Reliability | 60 | Regression suite, interrupted turn recovery, duplicate claim prevention | Soak, power-loss restore |
| Testing | 60 | Unit, integration, CLI fault tests | Live provider tests, physical Mac tests |
| Documentation | 60 | Build instructions, benchmark evidence, implementation matrix | Validated Mac walkthrough, complete API reference |
| Production readiness | 20 | Optimized Linux build | Security clearance, signed Mac distribution, full acceptance, release approval |

### Evidence boundaries

[PR run 51116088860](https://github.com/krtvysinghhhh/Mars/actions/runs/51116088860) passed both platforms at 8aabc87. The separate push run 51116076685 had a cancelled macOS job. [Push run 51218260960](https://github.com/krtvysinghhhh/Mars/actions/runs/51218260960) passed both platforms at 4bb9d71. [Push run 51219394349](https://github.com/krtvysinghhhh/Mars/actions/runs/51219394349) passed both jobs at b67c03a, including the previous Swift helper integration. [PR run 51219402888](https://github.com/krtvysinghhhh/Mars/actions/runs/51219402888) passed both jobs including the SwiftUI build and process integration. Neither run tests the new SQLCipher version of the app.

The alias fix passed push 51223418860. Hosted pushes 51224535520 and 51224850868 and [PR 51350180868](https://github.com/krtvysinghhhh/Mars/actions/runs/51350180868) passed both platforms. Job 158643547502 demonstrates the Swift runner and real disposable Keychain create, reopen and cleanup. These earn the Keychain and private storage gates. Physical lock state, signed upgrades and diagnostic privacy remain open. Text copies alone do not close the attachment portability gate. No additional performance points for a CPU fixture.

### Remaining order

1. Validate the latest SwiftUI workflow on a physical M2. Add stronger helper containment, app-wide limits and cancellation under process failure.
2. Validate encrypted backup, migration and recovery after reboot and lock with a device-only Keychain entry before storing user data. Complete permission and credential review.
3. Complete attachment portability and retention, then validate provider-specific discovery, usage and fallback with authorized credentials.
4. Validate Metal and MLX on actual hardware. Gate simultaneous loads on measured capacity.
5. Implement reviewed coding actions and agent execution in isolation before enabling workflows. Add research evidence checks and media support.
6. Complete soak tests, independent security and license reviews, signing and update verification before any stable decision.

The b52d372 Mac PR job failed in the temporary reply assertion. The fix at 66bce42 preserves intentional whitespace and passed the hosted Mac harness at 5f6af94 in job 158678994603. The sidecar and writer regressions at 4166b0f strengthen existing storage coverage. No new gate is awarded for these fixes or for host-only profiling. See [live PR checks](https://github.com/krtvysinghhhh/Mars/pull/1/checks) for the latest platform results.

The folder scan discovers candidates in an explicitly selected directory. It cannot independently verify compatible runtimes, a signed catalog or accelerated execution. No additional acceptance gate is awarded. The reference Mac, current model files, Instruments, authorized cloud API accounts and distribution signing identity are unavailable here. The renderer, direct scan and credential controls require the latest hosted and physical validation.

### 2026-12-24 acceptance update

Physical M2 verification of HEAD `86a3d58` plus the rename/timeline-queue change set:
build, formatting, Clippy, Rust/Swift/python suites and hosted CI evidence are
recorded in docs/testing.md and reports/macos.md. Bonsai/Metal inference
is demonstrated with the existing patched runtime; Qwen shards on disk are incomplete
(blocked). Feature parity against OpenCode Desktop v2.6.7 (`e78283a`) is tracked in
reports/requirements.md. The 60-minute single-instance soak and final hands-on visual pass
remain open gates; scores above are unchanged by this checkpoint.

## Earlier test boundaries

| Scope | Classification | Evidence and limits |
|---|---|---|
| Async HTTP, split SSE, bounded cancellation | VERIFIED | Tests on synthetic HTTP and byte streams. No reconnection or resume ID support. |
| Full core and OS pressure controls | PARTIAL | Per-process limits only. No aggregate enforcement. |
| Cloud and local adapter coverage | PARTIAL | See [provider matrix](../docs/providers.md). |
| Local GGUF CPU | VERIFIED | Single tiny model. See [measurements](../docs/performance.md). |
| Model installation | PARTIAL | Pinned HTTPS and resume code, local HTTP fixture. No signed catalog. |
| Private storage | PARTIAL | Linux vault, snapshots and recovery pass. Physical Keychain, OS logging, power loss and secure lifecycle review remain open. |
| History and tasks | PARTIAL | V4 migrations, scoped context, reviewed text copies, encrypted session export, legacy CLI JSONL export, drafts, history, edit, branching, priority and dependency checks, recent task review and cancellation. No unattended executor. |
| Memory | PARTIAL | Manual project preferences only. Logical deletion cannot remove backups. |
| Code and research | PARTIAL | Bounded file previews and literal source excerpts. No autonomous writes or web synthesis. |
| SwiftUI and Keychain | PARTIAL | Build, signature, process test and disposable real Keychain round trip passed at 07b3e8f. Historical M2 interaction results predate this revision. |
| Learning, multimodal generation, MLX, XPC | NOT STARTED | See the remaining gates above. |
| Production release | BLOCKED | Missing hardware, credentials, licensing, security and implementation gates. |

The SwiftUI renderer supports incremental inline formatting, fenced code with basic keyword and number coloring, simple pipe tables and a small set of single-line math substitutions. Full TeX and language-aware parsing remain unsupported. The follow control permits pausing and returning to the latest reply. Check the current Mac job and physical validation report before relying on this development build.
