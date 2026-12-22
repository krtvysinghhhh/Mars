# Acceptance scorecard

These are conservative evidence scores at c2effff on Linux x86_64. They do not estimate percentage complete. Each named demonstrated gate earns 20 points. The final column lists the remaining gates, each worth 20. Missing or unverified gates earn zero. Run sh scripts/verify.sh and see TEST_REPORT.md and PERFORMANCE_REPORT.md. All capabilities beyond the documented implementations remain outstanding.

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
| macOS | 0 | None verified for current UI | Build, launch, Keychain, interactions, physical validation |
| Security | 40 | Link denial, explicit local routing | Private storage, sandbox, full audit |
| Performance | 40 | Linux memory sampling, query benchmark | Mac ceiling, UI latency, battery/thermal |
| Reliability | 60 | Regression suite, interrupted turn recovery, duplicate claim prevention | Soak, power-loss restore |
| Testing | 60 | Unit, integration, CLI fault tests | Live provider tests, physical Mac tests |
| Documentation | 60 | Build instructions, benchmark evidence, implementation matrix | Validated Mac walkthrough, complete API reference |
| Production readiness | 20 | Optimized Linux build | Security clearance, signed Mac distribution, full acceptance, release approval |

## Remaining order

1. Validate macOS CI and the SwiftUI process boundary. Add stronger helper containment, app-wide limits and cancellation under process failure.
2. Protect private records and validate backup and migration before storing user data. Complete permission and credential review.
3. Add bounded conversation context and portable data, then validate provider-specific discovery, usage and fallback with authorized credentials.
4. Validate Metal and MLX on actual hardware. Gate simultaneous loads on measured capacity.
5. Implement reviewed coding actions and agent execution in isolation before enabling workflows. Add research evidence checks and media support.
6. Complete soak tests, independent security and license reviews, signing and update verification before any stable decision.
