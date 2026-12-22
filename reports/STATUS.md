# Headless development checkpoint

These numbers refer to the ten product steps. The engineering specification uses a separate M0–M12 schedule. No stable release is authorized. Step 2 is outside this branch.

| Step | Implemented | Missing before completion |
|---|---|---|
| 1 Core | Locked Rust library and CLI, C ABI for version and pressure classification, bounded per-line and aggregate stream reads | Async scheduling, global backpressure, live footprint sampler, Swift integration, Apple Silicon traces and automated CI |
| 3 Providers | Eight named destinations across three text formats, custom HTTPS library constructor, loopback mode, redirect rejection and HTTP error classification | Live conformance, discovery, pricing, retry and consent-aware fallback, tools, Azure, AWS and remaining adapters |
| 4 Local | OpenAI-compatible loopback, external llama-completion launcher, basic GGUF v2/v3 header check and checked memory arithmetic | Real model tests, integrated Metal/MLX runtimes, secure downloads, capacity measurement, auto-tuning and unloading |
| 5 Conversations | Schema migration, scoped previews, literal FTS, append, snapshot branches, pin/archive flags | Full message retrieval, edit/regeneration UI, attachments, sync/export, retention and temporary sessions |
| 6 Memory | Project-scoped explicit preferences, case-normalized upsert, expiry filtering and delete | Encryption, secure purge, semantic retrieval, automated learning, review and source lifecycle |
| 7 Code | Read-only bounded UTF-8 preview of a trusted static project tree | OS sandbox, concurrent path safety, editor, terminal, Git, LSP, MCP, approval, rollback and device tests |
| 8 Agents | Durable task queue with atomic claims and terminal states, deterministic model selection respecting permission, context, cost and locality | Execution, recurring triggers, crash recovery, model collaboration and agent controls |
| 9 Research | Plain text ingestion with bounded literal excerpts and source IDs | Verified web citations, multimodal input/output, document formats and artifacts |
| 10 Release | Lockfile, verification script, negative tests, working-tree hygiene | Audit, license decision, Keychain, signing, updates, crash recovery, physical Mac profiling and soak tests |

## Test evidence and limits

The development build ran 11 Rust integration cases, five original SQLite cases and four CLI process tests on Linux x86_64. The loopback fixture uses real HTTP with synthetic responses. The worker fixture checks invocation and environment isolation using a shell stand-in. Neither fixture evaluates model quality or speed. The existing SQLite timings describe the original SQL benchmark only.

The transport uses synchronous ureq on this branch. Cancellation is cooperative between lines and can wait for the network timeout. Only single-line JSON SSE data events are handled. The memory policy accepts supplied measurements. It cannot enforce a physical ceiling. Keep development files and credentials separate. The CLI is unsuitable for untrusted repositories, private records or unattended execution.
