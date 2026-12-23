# Acceptance scorecard

These are conservative evidence scores using Linux x86_64 results at 2cfcb4c and the last confirmed macOS build at 4bb9d71. They do not estimate percentage complete. Each named demonstrated gate earns 20 points. The final column lists the remaining gates, each worth 20. Missing or unverified gates earn zero. Run sh scripts/verify.sh and see TEST_REPORT.md and PERFORMANCE_REPORT.md. All capabilities beyond the documented implementations remain outstanding.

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
| macOS | 20 | SwiftUI build and bundle signature at 4bb9d71 | Launch, Keychain, interactions, physical validation |
| Security | 40 | Link denial, explicit local routing | Private storage, sandbox, full audit |
| Performance | 40 | Linux memory sampling, query benchmark | Mac ceiling, UI latency, battery/thermal |
| Reliability | 60 | Regression suite, interrupted turn recovery, duplicate claim prevention | Soak, power-loss restore |
| Testing | 60 | Unit, integration, CLI fault tests | Live provider tests, physical Mac tests |
| Documentation | 60 | Build instructions, benchmark evidence, implementation matrix | Validated Mac walkthrough, complete API reference |
| Production readiness | 20 | Optimized Linux build | Security clearance, signed Mac distribution, full acceptance, release approval |

## Evidence boundaries

[PR run 51116088860](https://github.com/krtvysinghhhh/Mars/actions/runs/51116088860) passed both platforms at 8aabc87. The separate push run 51116076685 had a cancelled macOS job. [Push run 51218260960](https://github.com/krtvysinghhhh/Mars/actions/runs/51218260960) passed both platforms at 4bb9d71. Recheck the latest branch before accepting the Swift changes. The new Swift runner check in 2cfcb4c has no local macOS result.

Bounded opt-in history, loopback model discovery and plaintext transcript export passed Linux tests. The discovery gate requires live validation. Export lacks attachments and restore. CLI memory measurements exclude SwiftUI and do not close the Mac ceiling gate.

## Remaining order

1. Validate macOS CI and the SwiftUI process boundary. Add stronger helper containment, app-wide limits and cancellation under process failure.
2. Protect private records and validate backup and migration before storing user data. Complete permission and credential review.
3. Complete attachment portability and retention, then validate provider-specific discovery, usage and fallback with authorized credentials.
4. Validate Metal and MLX on actual hardware. Gate simultaneous loads on measured capacity.
5. Implement reviewed coding actions and agent execution in isolation before enabling workflows. Add research evidence checks and media support.
6. Complete soak tests, independent security and license reviews, signing and update verification before any stable decision.
