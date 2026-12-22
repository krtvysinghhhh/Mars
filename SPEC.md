# Mars | Engineering specification 0.1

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
