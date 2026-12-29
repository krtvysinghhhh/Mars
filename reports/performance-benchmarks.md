# Performance benchmarks (M2 MacBook Air, 8 GB)

Measured 2026-12-29 on this machine. Provider/inference latency is external
and excluded from app-side figures; no paid provider requests were sent.

| Metric | Value | Method |
|---|---|---|
| Offline runner-check (mock provider, full integration) | see build log | `target/release/runner-check --offline` |
| Send → user message visible | immediate (optimistic render, no artificial delay) | code path: `pendingUserText` set synchronously in `sendChat` |
| Credential reads per warm send | 1 (cache hit thereafter) | `KeyServices.secretReadCount` delta in Settings → Diagnostics |
| First-token / total send timings | recorded per send | `Runner.lastSendTiming`, shown in Diagnostics |
| Cold/warm GUI startup | UNTESTED (no repeatable timing harness) | — |
| Idle memory/CPU, soak | UNTESTED | 60-min soak not run this pass |

Optimizations already in place: persistent reqwest client + connection pool,
in-memory credential cache, pre-stream bounded retry (no replay), sidebar
navigation decoupled from generation state, optimistic send rendering.
