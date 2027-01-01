# Acceptance scorecard

## Obsidian Precision · 25 December 2026

The [design coverage table](OPENCODE_PARITY_MATRIX.md) tracks changes from 88aac6b. Native view captures are separate from device acceptance. Previous physical observations apply to earlier builds. No score increase is assigned for source changes alone. Outstanding gates include actual M2 window and keyboard checks, VoiceOver, memory pressure, real Qwen and Bonsai, authenticated cloud providers, execution isolation and extension security. The development bundle is ad hoc signed on hosted macOS. No deployment to an end-user Mac, Developer ID signature or notarization is claimed.

## Desktop development pass · 25 December 2026

See the [source comparison](OPENCODE_PARITY_MATRIX.md) and [test evidence](TEST_REPORT.md). The prior scores remain unchanged. No physical acceptance points were awarded.

- Implemented pending device testing — drag resizing, first-launch storage choices, Privacy & Storage, session actions, pinned and archived lists, multi-file text review, keyboard palette, shared provider editor, favorites and saved gateway selection.
- Partially implemented — provider capability detail, persistent preferences, model filtering, conversation management and connection errors. Live credentials and physical multi-window recovery remain unverified.
- Outstanding engineering — image and PDF ingestion, clipboard images, portable original files, account and OAuth flows, full settings coverage, isolated coding changes and rollback, agent execution, extension and MCP permissions, nested OpenCode audit and real-model validation.
- Device gate — run scripts/verify.sh and scripts/mac.sh locally. The latter builds target/Mars.app. No new installation on the user's Mac is confirmed. Keep PR 1 in draft.

## Prior record

Linux verification covers 72 automated checks, 28 release repeats and a separate encrypted profile. Hosted macOS and Ubuntu passed the routing and conversation update at 07b3e8f. Later native changes require their own CI evidence. See MACOS_VALIDATION_REPORT.md for historical physical checks. The scores do not estimate percentage complete. Each named demonstrated gate earns 20 points. The final column lists the remaining gates, each worth 20. Missing or unverified gates earn zero. Run sh scripts/verify.sh and see TEST_REPORT.md and PERFORMANCE_REPORT.md. All capabilities beyond the documented implementations remain outstanding.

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

## Evidence boundaries

[PR run 51116088860](https://github.com/krtvysinghhhh/Mars/actions/runs/51116088860) passed both platforms at 8aabc87. The separate push run 51116076685 had a cancelled macOS job. [Push run 51218260960](https://github.com/krtvysinghhhh/Mars/actions/runs/51218260960) passed both platforms at 4bb9d71. [Push run 51219394349](https://github.com/krtvysinghhhh/Mars/actions/runs/51219394349) passed both jobs at b67c03a, including the previous Swift helper integration. [PR run 51219402888](https://github.com/krtvysinghhhh/Mars/actions/runs/51219402888) passed both jobs including the SwiftUI build and process integration. Neither run tests the new SQLCipher version of the app.

The alias fix passed push 51223418860. Hosted pushes 51224535520 and 51224850868 and [PR 51350180868](https://github.com/krtvysinghhhh/Mars/actions/runs/51350180868) passed both platforms. Job 158643547502 demonstrates the Swift runner and real disposable Keychain create, reopen and cleanup. These earn the Keychain and private storage gates. Physical lock state, signed upgrades and diagnostic privacy remain open. Text copies alone do not close the attachment portability gate. No additional performance points for a CPU fixture.

## Remaining order

1. Validate the latest SwiftUI workflow on a physical M2. Add stronger helper containment, app-wide limits and cancellation under process failure.
2. Validate encrypted backup, migration and recovery after reboot and lock with a device-only Keychain entry before storing user data. Complete permission and credential review.
3. Complete attachment portability and retention, then validate provider-specific discovery, usage and fallback with authorized credentials.
4. Validate Metal and MLX on actual hardware. Gate simultaneous loads on measured capacity.
5. Implement reviewed coding actions and agent execution in isolation before enabling workflows. Add research evidence checks and media support.
6. Complete soak tests, independent security and license reviews, signing and update verification before any stable decision.

The b52d372 Mac PR job failed in the temporary reply assertion. The fix at 66bce42 preserves intentional whitespace and passed the hosted Mac harness at 5f6af94 in job 158678994603. The sidecar and writer regressions at 4166b0f strengthen existing storage coverage. No new gate is awarded for these fixes or for host-only profiling. See [live PR checks](https://github.com/krtvysinghhhh/Mars/pull/1/checks) for the latest platform results.

The folder scan discovers candidates in an explicitly selected directory. It cannot independently verify compatible runtimes, a signed catalog or accelerated execution. No additional acceptance gate is awarded. The reference Mac, current model files, Instruments, authorized cloud API accounts and distribution signing identity are unavailable here. The renderer, direct scan and credential controls require the latest hosted and physical validation.

## 2026-12-24 acceptance update

Physical M2 verification of HEAD `86a3d58` plus the rename/timeline-queue change set:
build, formatting, Clippy, Rust/Swift/python suites and hosted CI evidence are
recorded in TEST_REPORT.md and PHYSICAL_ACCEPTANCE_REPORT.md. Bonsai/Metal inference
is demonstrated with the existing patched runtime; Qwen shards on disk are incomplete
(blocked). Feature parity against OpenCode Desktop v2.6.7 (`e78283a`) is tracked in
FEATURE_PARITY.md. The 60-minute single-instance soak and final hands-on visual pass
remain open gates; scores above are unchanged by this checkpoint.
