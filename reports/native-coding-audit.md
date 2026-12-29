# Mars coding workspace

Mars uses SwiftUI and AppKit for the desktop interface and Rust for storage,
model requests and workspace operations. Build with `sh scripts/mac.sh` and
run `sh scripts/verify.sh` for the core checks. The build writes `target/Mars.app`.

## Editing and recovery

Marsian keeps separate drafts for each session. File edits require a reviewed
diff. A change to the project, session, folder identity, path, file revision or
proposed text invalidates that review. Editor checkpoints last until the tab
closes. The Git inspector reads local objects and does not change repository state.

## Reference scope

The initial [OpenCode 2.6.7](https://github.com/anomalyco/opencode/releases/tag/v2.6.7)
[inventory](native-coding-inventory.csv) records 39 desktop feature directories, 19 plugin directories, 22 settings modules, 19 CLI handler entries, 90 desktop action identifiers, 214 HTTP operations on 174 paths and 140 schema fields. These overlap. This is a reference index, not a count of working Mars features. Compare with the older OPENCODE_PARITY_MATRIX.md, which predates the native file editor, commands, project references and plugin work.

Reference-only checks used disposable sessions, rename, search, archive and restore, fork, interruption, restart and a loopback model fixture. Native parity remains unverified for these flows as a group. No credentials, external engine or reference source are required to build Mars.

## 29 December, afternoon build

Started on d0aafbb with unfinished terminal, Git, speech and summary changes. The prior installed 8be1ce2 differed from that baseline only in the physical acceptance report. Native source revision 1f2f2b0 includes 88f5a00 (provider, storage and Git), fc38ea5 (terminal), b483691 (desktop integration) and the Swift inspector. No third-party product engine is bundled.

The [combined reference ledger](unified-feature-matrix.csv) supersedes the original totals. The original file mislabeled 543 rows as partial without individual evidence, shifted fields on 37 T3 rows and repeated eight identifiers. The 13 historic text overlaps were candidate matches. They cannot justify subtracting 13 features. The updated 754 records include 159 additional T3 actions and service methods plus 15 Jan and Hermes workflows. Sources are pinned per row. Of these, 15 are mapped aliases, one is platform-specific, 4 local terminal operations are verified within their stated scope, 50 rows are partial, 27 missing and 657 unassessed. These are reference records at different levels of detail. Unique product feature totals and overall implementation percentages remain unknown.

Automated evidence includes scripts/verify.sh, tests/library.py, tests/provider_stream.rs, tests/vault.py, tests/terminalcheck.swift and tests/SwiftInspectionCheck.swift. Microbenchmarks on M2 in optimized builds, excluding network and inference, measured median summary time for 50 messages totaling 3,601,450 bytes at 260.23 to 53.77 ms (now bounded samples and background work), 2 MiB SSE parsing with 12-byte deltas at 37.85 to 14.73 ms and 4096-byte deltas at 3.40 to 1.44 ms, and twelve terminal redraws at 18.40 to 8.37–8.51 ms. No live credential test or model download.

Next work includes physical acceptance of speech and library flows, Git mutations and worktree creation, repository-wide language intelligence, cross-process provider pooling, automatic summary retrieval, remote connections, unattended workflows, deep reference comparison and native UI accessibility checks. The existing installer keeps the outgoing bundle under ~/Library/Application Support/Mars/Backups.noindex/Mars.app. The prior backup was separately preserved under prior.m7idii.
