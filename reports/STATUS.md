# Mars development status

Baseline f8f9f26. Implementation tested on Linux at 07b65fd97e85ed9d7f95fc50ac7ee346feaaa29a. The original design milestone remains excluded. Run sh scripts/verify.sh on Linux x86_64 to reproduce 49 tests and the release protocol check. See [test evidence](../TEST_REPORT.md) and [acceptance scorecard](../REMEDIATION_STATUS.md).

| Scope | Classification | Evidence and limits |
|---|---|---|
| Async HTTP, split SSE, bounded cancellation | VERIFIED | Tests on synthetic HTTP and byte streams. No reconnection or resume ID support. |
| Full core and OS pressure controls | PARTIAL | Per-process limits only. No aggregate enforcement. |
| Cloud and local adapter coverage | PARTIAL | See [provider matrix](../PROVIDER_MATRIX.md). |
| Local GGUF CPU | VERIFIED | Single tiny model. See [measurements](../PERFORMANCE_REPORT.md). |
| Model installation | PARTIAL | Pinned HTTPS and resume code, local HTTP fixture. No signed catalog. |
| Private storage | PARTIAL | Linux vault, snapshots and recovery pass. Physical Keychain, OS logging, power loss and secure lifecycle review remain open. |
| History and tasks | PARTIAL | V4 migrations, scoped context, JSONL export, drafts, history, edit, branching, priority and dependency checks. No unattended executor. |
| Memory | PARTIAL | Manual project preferences only. Logical deletion cannot remove backups. |
| Code and research | PARTIAL | Bounded file previews and literal source excerpts. No autonomous writes or web synthesis. |
| SwiftUI and Keychain | PARTIAL | Build, signature and the earlier process test passed at b67c03a. Recheck the encrypted runner and Keychain separately. No physical interaction results. |
| Learning, multimodal generation, MLX, XPC | NOT STARTED | See [remaining gates](../REMEDIATION_STATUS.md). |
| Production release | BLOCKED | Missing hardware, credentials, licensing, security and implementation gates. |
