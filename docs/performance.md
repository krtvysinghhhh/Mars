# Performance evidence

> Historical evidence applies to the revisions and environments described below. Recheck open issues against the target build.

## Obsidian Precision · 25 December 2026

Physical M2 comparison is blocked by lack of access. No new active footprint, resident memory, helper total, battery, launch or Metal throughput measurements were taken. Local accounting tests validate the arithmetic only. The 100 MB aggregate normal-use client target remains open. Design changes retain lazy message and model rows. Composer sizing stops at seven visual line estimates. The inspector is constructed on demand and Code review accepts at most 64 KiB on each side. No idle timer or worker was added.

## Desktop development pass · 25 December 2026

Earlier M2 observations recorded about 43 MB idle footprint, 86.6 MB idle RSS and a roughly 127 MB startup transient. There is no corresponding measurement for this revision. No physical Mac, Xcode Instruments or local model installations are connected here. The 100 MB aggregate active client target remains UNVERIFIED. Neither test counts nor CI process memory measure the physical client.

On the M2 record launch, idle, long streaming, cancel, model switch and post-close samples. Record simultaneous footprint of the app and each non-inference helper, RSS and compression separately, then worker footprint and combined memory. Check the return to idle after repeated cycles. Keep real Qwen and Bonsai results separate from protocol fixtures.

## Prior record

On Linux x86_64, sh scripts/verify.sh produced an optimized CLI. Run python3 scripts/measure.py /absolute/path/to/llama-cli /absolute/path/to/stories260K.gguf. This samples /proc RSS for each direct process with a 2 ms sleep between scans. Only use this script on Linux. Each sample can miss short peaks and shared pages can be counted twice.

reports/gguf-linux.json records three fresh worker launches at cf273d4, llama.cpp b5401, CPU, 1,185,376-byte GGUF, 292,800 parameters. TTFT was not instrumented. The model is a smoke test. These rates cannot predict practical chat-model throughput.

| Run | Wall ms | Load ms | Prompt tokens/s | Decode tokens/s | Client bytes | Worker bytes | Combined bytes |
|---|---:|---:|---:|---:|---:|---:|---:|
| 1 | 611.23 | 159.29 | 6090.13 | 823.31 | 2260992 | 36810752 | 39071744 |
| 2 | 1228.97 | 111.79 | 965.44 | 284.33 | 2232320 | 36896768 | 39129088 |
| 3 | 515.46 | 181.58 | 7763.98 | 1585.40 | 2236416 | 36958208 | 39194624 |

The prompt had only five tokens. CPU contention and caching are uncontrolled. Worker figures include resident model pages. File size does not measure resident weight memory. No Metal, MLX, energy, thermal or physical M2 results are available.

The stalled mock request cancelled in 22.13 ms in one Linux run of cargo test --test transport -- --nocapture. Baseline cancellation depended on a blocking read. No paired baseline time exists.

python3 tests/storage.py bench uses 100,000 synthetic messages and 200 warm samples per query. Search p95 was 0.937 ms in the original fixture, 5.779 ms under load and 2.096 ms on repeat. Page p95 on repeat was 0.427 ms. The repeat was slower than the original. This harness measures migration 001 queries only. See reports/storage-repeat.json. No end-to-end speed gain is established. The 100,000,000-byte client gate remains open.

Development evidence at `c2effff` on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](testing.md) · [Open gates](../reports/qualification.md)

## End-to-end CLI search

At c2effff on Linux, python3 scripts/bench_cli.py created a v1 database of 100,000 messages, ran one release CLI search including migration to v4 (35.21 ms), then launched 30 more CLI processes for distinct searches. The median including process startup and JSON decoding was 13.58 ms, p95 39.35 ms and maximum 49.48 ms. Every result page had 50 rows from the expected session and term. SQLite integrity_check passed. See reports/cli-linux.json. The earlier informal CLI p95 was 19.48 ms under different conditions. Timing varies with host load and the migration trial is new. A controlled regression investigation is open.

## CLI checkpoint at 2cfcb4c

Linux x86_64 release build with 100,000 synthetic messages. The final search run measured 10.88 ms for migration plus first search, then 4.47 ms median, 11.61 ms p95 and 17.72 ms maximum over 30 fresh processes. Integrity passed. An earlier run at 4bb9d71 had 3.83 ms median and 10.67 ms p95. Host load varied. See reports/search-linux.json for the final samples.

Run python3 scripts/bench_rss.py after the release build. A small C launcher records wait4 peak RSS separately for each child, reducing contamination by Python's pre-exec footprint. The first trial with this launcher peaked at 6,160,384 bytes. The final trial in reports/rss-cli-linux.json measured the following.

| Operation | Peak child RSS in bytes |
|---|---:|
| Migration and first search | 5,210,112 |
| Search | 5,283,840 |
| History page | 4,235,264 |
| Export | 6,193,152 |

The 26,566,874-byte export passed ordered ID and terminal count checks. This test fails above 100,000,000 bytes for any measured child. Aggregate client memory, GUI overhead, streaming, inference workers, CPU, GPU, energy and physical Apple Silicon remain unmeasured in this run.

## Encrypted storage at 40fdb12

Run python3 scripts/bench_vault.py after a release build. The script creates a disposable v4 fixture with 100,000 messages and passes an ephemeral key over stdin. Each operation includes a fresh helper and a wait4 measurement launcher. It checks the original encrypted vault and restored search results. The output vault measured 34,365,440 bytes. Raw measurements are in [reports/vault-linux.json](../reports/vault-linux.json).

| Linux x86_64 operation | Runs | Median ms | p95 ms | Highest child RSS in bytes |
|---|---:|---:|---:|---:|
| Migration | 1 | 10803.638 | — | 14327808 |
| Search | 30 | 20.953 | 24.185 | 8577024 |
| History | 30 | 9.830 | 14.202 | 7524352 |
| Backup | 1 | 11622.610 | — | 14266368 |
| Restore | 1 | 10983.450 | — | 14217216 |
| Verification | 1 | 723.081 | — | 9543680 |

The first exploratory migration with per-row indexing took 32,438.048 ms and peaked at 11,849,728 bytes. Rebuilding the index once increased peak RSS and reduced elapsed time in this sample. The host was shared and these single trials do not establish a general speedup. Search is materially slower than earlier plaintext measurements. Startup, wrapping, authentication and database access are combined here.

No SwiftUI, Keychain, inference process or aggregate client measurement is included. The 100 MB client gate, physical M2 timing, GPU usage and energy remain open.

## Direct GGUF completion at 8eca018

[Raw samples](../reports/direct-linux.json) cover five fresh llama.cpp b5401 CPU invocations on Linux x86_64. Each used a five-token prompt and 255 decode steps on the 292,800-parameter stories fixture. Run `python3 scripts/bench_direct.py /path/to/llama-cli /path/to/stories.gguf` with the exact SHA-256 in the report.

| Metric | Median | Range |
|---|---:|---:|
| Launch to first visible output | 42.928 ms | 30.948–115.023 ms |
| Engine decode tokens/s | 3594.99 | 3356.32–3890.69 |
| Total wall time | 128.850 ms | 111.208–206.049 ms |

First visible output includes startup and pipe buffering. It approximates time to first token. The 2,048-token plan estimated 1,310,720 KV bytes. The 539,367,008-byte plan includes a fixed scratch allowance and is not measured RSS. This tiny fixture demonstrates the execution path only. No physical M2, native UI, Metal, MLX, energy or aggregate memory result is available. The 100,000,000-byte client limit remains unverified.

## Native client sampling protocol

On the physical Mac select the running Mars PID in Activity Monitor. Use one app instance. Run `python3 scripts/client_rss.py PID --seconds 60` separately during idle, history search, loopback streaming and cancellation, then direct generation. Use synthetic content. Record the build, model and scenario with each JSON result. Capture launch separately with Instruments. Record memory pressure, CPU, energy and GPU activity alongside the samples.

The sampler waits 100 ms between process listings. It counts Mars and all descendants as client except llama-cli and its subtree. Combined peak sums concurrent observations. Exit 1 signals an observed client breach of 100,000,000 bytes. Missing or renamed roots invalidate the run. Servers started outside the app require separate measurements. Shared pages can be counted twice, short peaks can be missed and RSS differs from Apple physical footprint. Compare with Instruments before drawing conclusions. A sampled result below target cannot prove a hard ceiling.

## Encrypted search profiling after the native stream repair

Linux x86_64, Rust 1.88.0 release. Run `cargo build --release --locked` then `cargo test --release --locked --lib encrypted_search_profile -- --ignored --nocapture` twice. [Raw timings and plans](../reports/encrypted-search-linux.json) use microseconds. Each run creates a fresh SQLCipher vault with 100,000 synthetic messages and rebuilds FTS once. Each of 30 terms matches 100 messages. The test checks the top 50, the leading tie-break ID and identical results across both searches and the CLI.

| Median / nearest-rank p95 in ms | Run A | Run B |
|---|---:|---:|
| Unlock | 1.637 / 3.437 | 1.474 / 3.066 |
| First search on a new connection | 7.381 / 12.630 | 7.566 / 20.052 |
| Same search on that connection | 2.375 / 3.774 | 2.636 / 14.926 |
| Connection close | 2.672 / 5.000 | 2.558 / 3.677 |
| Separate fresh helper, end to end | 21.849 / 29.682 | 19.420 / 39.868 |

The first query has a fresh SQLite page cache. The OS cache can already be warm. The helper runs last with a separate connection and includes process startup, pipes, serialization and teardown. Do not subtract medians to infer launch time. Earlier independent helper medians were 20.953, 52.140 and 28.389 ms. Variation affected both fresh processes and repeated queries. No isolated cause was established for the 52.140 ms run.

Both plans use the FTS5 MATCH index, integer message key and session primary key. A temporary B-tree preserves relevance and descending ID order. No missing lookup index was observed. Reuse warrants testing for interactive searches, subject to vault-lock and memory limits. The measurements do not justify reducing SQLCipher settings or changing ordering. No production speedup claimed.

The [post-selection repeat](../reports/direct-linux-repeat.json) ran five launches on the same small CPU fixture. Median launch to visible output was 79.649 ms, decode was 2467.63 tokens/s and total wall time was 204.402 ms. These timings were slower than the first run. Single-model execution does not invoke the variant picker. Host conditions were uncontrolled. These figures cannot predict interactive M2 or chat-model performance.

## Encrypted search on Apple M2

At `5f6af94`, the opt-in profile ran on macOS 27.2.1 and an Apple M2 with 8 GB unified memory using Rust 1.100.1. It created a fresh encrypted fixture containing 100,000 synthetic messages, rebuilt FTS once, and ran 30 distinct terms. The release CLI was launched separately for every end-to-end sample. [Raw samples and query plans](../reports/encrypted-search-macos.json) are in microseconds.

| Median / nearest-rank p95 | Time |
|---|---:|
| Vault unlock | 0.503 / 0.838 ms |
| First search on a new connection | 3.138 / 4.143 ms |
| Repeat search on that connection | 1.679 / 2.131 ms |
| Connection close | 2.931 / 3.459 ms |
| Fresh helper end to end | 11.401 / 17.696 ms |

One initial helper sample was 302.036 ms during cold startup; the maximum is retained in the raw data and is not treated as representative. This synthetic search profile measures neither UI latency nor aggregate app memory, inference, GPU use, energy, thermal behavior, or the hard client-memory ceiling. It does not establish a production speedup against Linux.

## Native app on Apple M2 (2026-12-23)

Measured on the physical M2 (8 GB unified memory), macOS 27.2.1, with the `MARS_UI_TEST`
build of `macos/mars.swift` using the disposable test profile (the only difference from
the shipped build is the injected vault key and the data-directory override). One app
instance, no helper running, window open on the chat screen.

| Sample | RSS | Physical footprint (`top` MEM) | Compressed | CPU |
|---|---:|---:|---:|---:|
| Launch transient (first seconds) | 127,280 KB | 57 MB+ | — | burst during startup |
| Idle after warm-up (3 samples, 2 s apart) | 86,640 KB | 43 MB | 35 MB+ | 0.0 % |

- No `mars-core` helper is resident at idle: Rust work runs on demand per operation and
  exits, so idle cost is the SwiftUI app only.
- The launch transient is roughly 1.5× the settled RSS; it falls back within seconds.
- `ps` RSS counts shared pages and is not Apple physical footprint; both values are shown.
  These are single-session samples, not an Instruments trace.
- A streaming round trip against a loopback OpenAI-compatible fixture completed with the
  reply persisted to the encrypted vault; interactive latency is dominated by the helper
  (encrypted search helper: 11.4 ms median / 17.7 ms p95 end to end at `5f6af94`, see the
  section above).
- Aggregate client memory during inference, GPU use, energy and thermal behavior remain
  unmeasured; the 100,000,000-byte client gate is not established by these samples.

## Launch and idle collection revision

Run sh scripts/profile_macos.sh on the M2. Sampling now follows the launched PID immediately for five seconds and then for 60 seconds at idle. A failed sample or an RSS budget breach returns a nonzero status. Capture active scenarios separately with python3 scripts/client_rss.py PID --seconds 300. The RSS report separates Mars, non-inference descendants and descendant llama-cli or llama-server trees. Combined peaks use simultaneous samples. External servers and detached processes require separate Instruments tracking.

RSS can double count shared pages. Sample startup latency to first usable window, navigation, compressed memory, app and helper physical footprints and orphan processes in Instruments. Short peaks can fall between samples. The historical transient was 127,280 KB RSS with about 57 MB physical footprint. Its cause remains open. The current Linux host supplies no new Mac measurements.

## CPU fixture after catalog integration

Five Linux x86_64 runs of scripts/bench_direct.py using llama.cpp b5401 and the existing 1,185,376-byte stories.gguf produced medians of 145.467 ms to first output, 1,366.247 ms wall time and 269.82 decode steps/s. [Raw samples](../reports/linux-catalog-fixture.json) include the digest, planner output and worker timings. These numbers describe only the tiny CPU protocol fixture. They cannot establish M2 performance, app startup, chat-model speed or the client memory budget.

## Encrypted search on the project workflow revision

[Thirty Linux x86_64 release samples](../reports/linux-project-search.json) on 100,000 synthetic messages passed the separate encrypted_search_profile test. Median unlock was 3.731 ms, first query 15.5885 ms, repeated query 5.926 ms, close 4.3595 ms and fresh process 49.047 ms. Maximum first query reached 310.689 ms and maximum fresh process reached 308.048 ms. The plan uses FTS, a message primary key lookup, session index and temporary ordering. The host showed substantial variability. These are distinct timed paths on a shared machine. No durability or encryption settings were relaxed.

## Apple M2 acceptance measurements 2026-12-24

Bonsai 9B via the pre-existing patched llama-server (`-ngl 99`, Metal MTL0 Apple M2,
`-c 2048 -np 1`), server-reported timings over two completions: prompt processing
45.6 and 41.7 tok/s; decode 20.0 and 20.7 tok/s; streamed time-to-first-token 0.31 s
warm. Inference server footprint was 445-594 MB and RSS 593-703 MB; that memory is
inference, reported separately from the non-inference budget. Stock Homebrew
llama.cpp 1.1.1 cannot load this model (tensor type 143 rejected). A 101-sample,
15-second RSS sampler over 25.2 minutes of mixed test activity (11 app relaunches)
recorded median 73.2 MB RSS, max 158.6 MB during launches, no resident helpers at
idle. It is not a clean single-instance soak; see reports/macos.md.

## Memory audit — native slice

Method: source inspection of `macos/mars.swift` and `src/`. No Instruments trace exists yet;
numbers below are structural facts, not measurements. Physical gates are listed at the end.

### Retention risks found

1. **Streaming buffer (fixed this slice).** The reader accumulated the full response in
   `Data` and re-decoded it to a new `String` for every UI snapshot — O(n²) CPU and repeated
   whole-string allocation/copy for long answers. It now decodes only new bytes and appends
   to one growing string. The byte cap (1 MiB chat / 6 MiB db output) already bounded the
   buffer itself.
2. **Single published output string.** `Runner.output` holds the entire visible result
   (history dumps up to the 6 MiB cap, exports, search pages). One owner, no copies in the
   vault layer — acceptable, but it means the detail `Text` lays out the whole string.
   Message-level virtualization (UI_UX_AUDIT #8) is the fix; not done yet.
3. **Per-action helper processes.** Each operation spins a fresh `mars-core` (measured
   end-to-end search cost on M2: 11.401 ms median including unlock and launch — see
   docs/architecture.md). Helpers exit per action; there is no resident Rust heap.
   The trade-off is latency, paid for isolation, and the measured cost is small.
4. **Credential copies.** The vault key `Data` is zeroed after framing; provider tokens are
   copied into the packet buffer which is zeroed after write. Swift `String` copies of keys
   in the UI (`@State key`) are cleared on save and on provider/section change.
5. **Model list.** Discovery retains up to 1,024 unique IDs with allowlisted metadata.
   Claude and Gemini can request up to 16 pages from the same endpoint within 30 seconds.
   Response limits are 2 MiB per page and 4 MiB total. Parsing and IPC add allocations.
6. **Caches.** Keychain snapshots are bounded at 512 KiB per account. SQLite page cache
   stays at about 2 MiB. Up to eight staged text copies share a 192 KiB limit. PDFKit and
   Vision run in a short-lived helper. The 4 MiB input limit does not bound decoded memory.
   Count its physical footprint alongside the client during extraction.
7. **Window duplication.** Each window owns a `Runner`. The direct-inference slot is static
   (one worker across all windows), but framed helpers are per-window; `active` guards stop
   a single window from queueing unbounded helpers.

### Structural facts (not measurements)

- No timers, polling loops, or background agents exist in the app; all work is user-initiated.
- `onDisappear` stops the window's worker, so closing a window does not leave a framed
  helper running. Direct llama.cpp workers rely on process-group/lifecycle handling in Rust
  plus the 180 s watchdog; orphan-on-crash remains a documented limit (docs/architecture.md).
- Sidebar/inspector/palette are created on demand (inspector) or are cheap system views;
  nothing loads models, network, or indexes at startup. `onAppear` only lists vault files.

### Blocked physical gates

Idle/active RSS vs the 100 MB ceiling, startup latency, retained growth over repeated
navigation, Instruments Allocations/Leaks, and energy/thermal behavior on the M2 have **not**
been measured for the GUI. `scripts/client_rss.py` (descendant sampler) and
`scripts/profile_macos.sh` are the reproducible harnesses; results must be recorded in
docs/performance.md before any budget claim is made.

The native renderer falls back to literal text above 32 KiB or 512 lines. Code highlighting stops beyond 8 KiB per block. Table grids are limited to eight columns and 32 rows per table. Completed rows compare source strings for reuse. These are input limits, not measured allocation bounds. Profile layout and repeated streaming updates on the target Mac.

## Performance benchmarks (M2 MacBook Air, 8 GB)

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
