# Desktop workspace

This development build targets macOS 13 or later. Before opening an older vault, make an encrypted backup in the previous build. Opening it upgrades the vault to schema 8. Older versions reject that schema. Keep the original key and use a new path when restoring.

## Working on a project

Choose the project, then use the chat tools menu to choose a directory. Saved project folders lets you name up to sixteen locations per project. Each saved entry contains the canonical path and local device and inode identifiers. Reopening requires an explicit selection and an identity check. A replacement directory requires a new selection. Forget removes the bookmark and leaves both the directory and current window selection alone. Full backups include these entries. Individual session exports exclude the bookmark registry. Existing transcripts and agent reports can still contain paths.

Project context and Git previews one source per turn. A folder preview lists names. A glob without a slash matches basenames and a glob with a slash matches relative paths. Search and glob stop at 500 entries or 40 results. Local skill discovery looks for SKILL.md in accessible directories. A selected skill is displayed as text with a checksum. Inspect the content before attaching. The checksum identifies the snapshot and does not establish trust. Filtered preview rows retain their row numbers and attaching sends the whole displayed snapshot, including any row comment. File editing saves a separate copy. Agent edits use the existing approval and checkpoint workflow.

Git diff compares up to 200 indexed regular files against working file bytes, with a 256 KiB file cap. The macOS reader accepts complete SHA-1 indexes v2 and v3 up to 4 MiB, and local loose blobs for individual comparisons. It uses the system zlib and CommonCrypto APIs. It skips inaccessible or ignored files, does not evaluate Git filters, and never invokes Git. This is a partial comparison. It cannot certify a clean worktree.

File commands lets you inspect an approved file using wc, head, tail or cat. Input is pinned to the command review and provided through stdin. The process working directory is / and the sandbox denies writes, subprocesses and networking. Project command denies take precedence. A sandbox startup failure stops the operation.

## Reviews and handoff

In the conversation menu choose Settle or Snooze. Return a conversation manually or wait for its snooze deadline. These are sidebar organization states. No execution is scheduled. Hand off selected messages attaches a reviewed selection of complete, loaded messages to a prompt-only chat with the chosen model. The existing chat remains open. Agent calls have their own history behavior.

Project automation queues prompts for manual review while the project is open on this Mac and its clock is enabled. The clock checks every 30 seconds and on wake. Multiple windows share the same project queue. Tasks and activity also supports manual dependencies. Queue each stage with the previous task number, begin its review, then record the result before the five-minute lease expires. Refresh Recent tasks after actions. Expire stale reviews marks expired leases failed. Pending dependents require successful completion and are never executed automatically.

Chat usage and pricing counts successful saved chat responses since opening the project in this window. Price inputs persist on the device. Totals depend on reported counts. Review all text for credentials and local details before sending. Pattern checks cannot identify every secret.

## Mars coding workspace

Mars uses SwiftUI and AppKit for the desktop interface and Rust for storage,
model requests and workspace operations. Build with `sh scripts/mac.sh` and
run `sh scripts/verify.sh` for the core checks. The build writes `target/Mars.app`.

### Editing and recovery

Marsian keeps separate drafts for each session. File edits require a reviewed
diff. A change to the project, session, folder identity, path, file revision or
proposed text invalidates that review. Editor checkpoints last until the tab
closes. The Git inspector reads local objects and does not change repository state.

### Reference scope

The initial [OpenCode 2.6.7](https://github.com/anomalyco/opencode/releases/tag/v2.6.7)
[inventory](../reports/native-coding-inventory.csv) records 39 desktop feature directories, 19 plugin directories, 22 settings modules, 19 CLI handler entries, 90 desktop action identifiers, 214 HTTP operations on 174 paths and 140 schema fields. These overlap. This is a reference index, not a count of working Mars features. Compare with the older reports/opencode.md, which predates the native file editor, commands, project references and plugin work.

Reference-only checks used disposable sessions, rename, search, archive and restore, fork, interruption, restart and a loopback model fixture. Native parity remains unverified for these flows as a group. No credentials, external engine or reference source are required to build Mars.

### 29 December, afternoon build

Started on d0aafbb with unfinished terminal, Git, speech and summary changes. The prior installed 8be1ce2 differed from that baseline only in the physical acceptance report. Native source revision 1f2f2b0 includes 88f5a00 (provider, storage and Git), fc38ea5 (terminal), b483691 (desktop integration) and the Swift inspector. No third-party product engine is bundled.

The [combined reference ledger](../reports/unified-feature-matrix.csv) supersedes the original totals. The original file mislabeled 543 rows as partial without individual evidence, shifted fields on 37 T3 rows and repeated eight identifiers. The 13 historic text overlaps were candidate matches. They cannot justify subtracting 13 features. The updated 754 records include 159 additional T3 actions and service methods plus 15 Jan and Hermes workflows. Sources are pinned per row. Of these, 15 are mapped aliases, one is platform-specific, 4 local terminal operations are verified within their stated scope, 50 rows are partial, 27 missing and 657 unassessed. These are reference records at different levels of detail. Unique product feature totals and overall implementation percentages remain unknown.

Automated evidence includes scripts/verify.sh, tests/library.py, tests/provider_stream.rs, tests/vault.py, tests/terminalcheck.swift and tests/SwiftInspectionCheck.swift. Microbenchmarks on M2 in optimized builds, excluding network and inference, measured median summary time for 50 messages totaling 3,601,450 bytes at 260.23 to 53.77 ms (now bounded samples and background work), 2 MiB SSE parsing with 12-byte deltas at 37.85 to 14.73 ms and 4096-byte deltas at 3.40 to 1.44 ms, and twelve terminal redraws at 18.40 to 8.37–8.51 ms. No live credential test or model download.

Next work includes physical acceptance of speech and library flows, Git mutations and worktree creation, repository-wide language intelligence, cross-process provider pooling, automatic summary retrieval, remote connections, unattended workflows, deep reference comparison and native UI accessibility checks. The existing installer keeps the outgoing bundle under ~/Library/Application Support/Mars/Backups.noindex/Mars.app. The prior backup was separately preserved under prior.m7idii.
