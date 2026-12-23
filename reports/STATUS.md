# Mars development status

Baseline f8f9f26. Implementation tested on Linux at 2cfcb4c23fd1e9a4fff804fb4709ce82d9bcce03. The original design milestone remains excluded. Run sh scripts/verify.sh on Linux x86_64 to reproduce the 37 development checks. See [test evidence](../TEST_REPORT.md) and [acceptance scorecard](../REMEDIATION_STATUS.md).

| Scope | Classification | Evidence and limits |
|---|---|---|
| Async HTTP, split SSE, bounded cancellation | VERIFIED | Tests on synthetic HTTP and byte streams. No reconnection or resume ID support. |
| Full core and OS pressure controls | PARTIAL | Per-process limits only. No aggregate enforcement. |
| Cloud and local adapter coverage | PARTIAL | See [provider matrix](../PROVIDER_MATRIX.md). |
| Local GGUF CPU | VERIFIED | Single tiny model. See [measurements](../PERFORMANCE_REPORT.md). |
| Model installation | PARTIAL | Pinned HTTPS and resume code, local HTTP fixture. No signed catalog. |
| History and tasks | PARTIAL | V4 migrations, scoped context, JSONL export, drafts, history, edit, branching, priority and dependency checks. No unattended executor. |
| Memory | PARTIAL | Manual project preferences only. Logical deletion cannot remove backups. |
| Code and research | PARTIAL | Bounded file previews and literal source excerpts. No autonomous writes or web synthesis. |
| SwiftUI and Keychain | PARTIAL | Build and signature passed at 4bb9d71. Run sh scripts/mac.sh for the new bridge check. No physical interaction results. |
| Learning, multimodal generation, MLX, XPC | NOT STARTED | See [remaining gates](../REMEDIATION_STATUS.md). |
| Production release | BLOCKED | Missing hardware, credentials, licensing, security and implementation gates. |
