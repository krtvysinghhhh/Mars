# Memory audit — native slice

Method: source inspection of `macos/Mars.swift` and `src/`. No Instruments trace exists yet;
numbers below are structural facts, not measurements. Physical gates are listed at the end.

## Retention risks found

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
   NATIVE_APP_ARCHITECTURE.md). Helpers exit per action; there is no resident Rust heap.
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

## Structural facts (not measurements)

- No timers, polling loops, or background agents exist in the app; all work is user-initiated.
- `onDisappear` stops the window's worker, so closing a window does not leave a framed
  helper running. Direct llama.cpp workers rely on process-group/lifecycle handling in Rust
  plus the 180 s watchdog; orphan-on-crash remains a documented limit (ARCHITECTURE.md).
- Sidebar/inspector/palette are created on demand (inspector) or are cheap system views;
  nothing loads models, network, or indexes at startup. `onAppear` only lists vault files.

## Blocked physical gates

Idle/active RSS vs the 100 MB ceiling, startup latency, retained growth over repeated
navigation, Instruments Allocations/Leaks, and energy/thermal behavior on the M2 have **not**
been measured for the GUI. `scripts/client_rss.py` (descendant sampler) and
`scripts/profile_macos.sh` are the reproducible harnesses; results must be recorded in
PERFORMANCE_REPORT.md before any budget claim is made.

The native renderer falls back to literal text above 32 KiB or 512 lines. Code highlighting stops beyond 8 KiB per block. Table grids are limited to eight columns and 32 rows per table. Completed rows compare source strings for reuse. These are input limits, not measured allocation bounds. Profile layout and repeated streaming updates on the target Mac.
