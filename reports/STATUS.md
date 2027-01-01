# Mars development status

The project workflow tests include an empty encrypted project and task review. The original design milestone remains excluded. Run sh scripts/verify.sh on Linux x86_64 to reproduce 72 tests, 28 release repeats and the release protocol check. See [test evidence](../TEST_REPORT.md) and [acceptance scorecard](../REMEDIATION_STATUS.md).

| Scope | Classification | Evidence and limits |
|---|---|---|
| Async HTTP, split SSE, bounded cancellation | VERIFIED | Tests on synthetic HTTP and byte streams. No reconnection or resume ID support. |
| Full core and OS pressure controls | PARTIAL | Per-process limits only. No aggregate enforcement. |
| Cloud and local adapter coverage | PARTIAL | See [provider matrix](../PROVIDER_MATRIX.md). |
| Local GGUF CPU | VERIFIED | Single tiny model. See [measurements](../PERFORMANCE_REPORT.md). |
| Model installation | PARTIAL | Pinned HTTPS and resume code, local HTTP fixture. No signed catalog. |
| Private storage | PARTIAL | Linux vault, snapshots and recovery pass. Physical Keychain, OS logging, power loss and secure lifecycle review remain open. |
| History and tasks | PARTIAL | V4 migrations, scoped context, reviewed text copies, encrypted session export, legacy CLI JSONL export, drafts, history, edit, branching, priority and dependency checks, recent task review and cancellation. No unattended executor. |
| Memory | PARTIAL | Manual project preferences only. Logical deletion cannot remove backups. |
| Code and research | PARTIAL | Bounded file previews and literal source excerpts. No autonomous writes or web synthesis. |
| SwiftUI and Keychain | PARTIAL | Build, signature, process test and disposable real Keychain round trip passed at 07b3e8f. Historical M2 interaction results predate this revision. |
| Learning, multimodal generation, MLX, XPC | NOT STARTED | See [remaining gates](../REMEDIATION_STATUS.md). |
| Production release | BLOCKED | Missing hardware, credentials, licensing, security and implementation gates. |

The SwiftUI renderer supports incremental inline formatting, fenced code with basic keyword and number coloring, simple pipe tables and a small set of single-line math substitutions. Full TeX and language-aware parsing remain unsupported. The follow control permits pausing and returning to the latest reply. Check the current Mac job and physical validation report before relying on this development build.
