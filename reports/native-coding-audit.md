# Mars native coding checkpoint

29 December 2026 · release/mars-desktop-integration · base 5db26d0 · working tree only

The deliverable is independent Mars functionality in SwiftUI, AppKit and Rust. The experimental external engine launcher, embedded view and temporary preview were removed. Do not reintroduce them. No installed Mars app, Keychain permissions or existing vault were replaced. The comparison target was [OpenCode 2.6.7](https://github.com/anomalyco/opencode/releases/tag/v2.6.7). No upstream implementation or assets are included.

## Current state

Marsian gained independent session runners and drafts, a native session list, Plan and Build, folder selection, project references, tools and approval history, branching and interrupted reply recovery. The native file workspace supports tabs, search, Git change inspection, skills, text edits, diff review, save and tab-local checkpoints. Rust binds edits to a project, session, folder identity, exact path, loaded revision and reviewed proposal. Test data is synthetic. Changes are uncommitted.

The initial repository verification passed. The latest command picker, message search and Swift-to-Rust editor tests still require integration and a clean rerun of scripts/mac.sh. Run CARGO_NET_OFFLINE=true sh scripts/verify.sh and CARGO_NET_OFFLINE=true sh scripts/mac.sh from the repository. The staged build is target/Mars.app.

## Open work

Full parity has not been established. Remaining work includes deep terminal and worktree workflows, code intelligence, agent configuration and delegation, compaction, extension hooks, remote machines and pairing, provider and OAuth coverage, sharing, updates, cross-window recovery, keyboard customization, performance and end-to-end native UI acceptance. The original installed-product audit was interrupted and is incomplete. Keep real credentials, paid calls, model downloads and installations out of local tests.

## Latest handoff

The duplicate test variable was fixed. MarsianCommands.swift and Marsian.swift now wire the command palette, slash actions, mode-specific model selection, message search with jump and paging, and preview of typed references. The rerun logs are target/native-check.log and target/mars-native-mac.log. Verify their exit results before claiming acceptance.

[Inventory](native-coding-inventory.csv) records 39 desktop feature directories, 19 plugin directories, 22 settings modules, 19 CLI handler entries, 90 desktop action identifiers, 214 HTTP operations on 174 paths and 140 schema fields. These overlap. This is a reference index, not a count of working Mars features. Compare with the older OPENCODE_PARITY_MATRIX.md, which predates the native file editor, commands, project references and plugin work.

Reference-only checks used disposable sessions, rename, search, archive and restore, fork, interruption, restart and a loopback model fixture. Native parity remains unverified for these flows as a group. No credentials, external engine or reference source are required to build Mars.

The corrected Swift test build, offline test suite and loopback runner_check.py passed with exit 0, including review, save, reopen, rejected stale write and session draft tests.

Final result: scripts/mac.sh passed with exit 0. The optimized target/Mars.app passed strict bundle verification and the Swift runner integration. No installation was performed.

## 29 December, afternoon build

Started on d0aafbb with unfinished terminal, Git, speech and summary changes. The prior installed 8be1ce2 differed from that baseline only in the physical acceptance report. Native source revision 1f2f2b0 includes 88f5a00 (provider, storage and Git), fc38ea5 (terminal), b483691 (desktop integration) and the Swift inspector. No third-party product engine is bundled.

The [combined reference ledger](unified-feature-matrix.csv) supersedes the original totals. The original file mislabeled 543 rows as partial without individual evidence, shifted fields on 37 T3 rows and repeated eight identifiers. The 13 historic text overlaps were candidate matches. They cannot justify subtracting 13 features. The updated 754 records include 159 additional T3 actions and service methods plus 15 Jan and Hermes workflows. Sources are pinned per row. Of these, 15 are mapped aliases, one is platform-specific, 4 local terminal operations are verified within their stated scope, 50 rows are partial, 27 missing and 657 unassessed. These are reference records at different levels of detail. Unique product feature totals and overall implementation percentages remain unknown.

Automated evidence includes scripts/verify.sh, tests/library.py, tests/provider_stream.rs, tests/vault.py, tests/TerminalCheck.swift and tests/SwiftInspectionCheck.swift. Microbenchmarks on M2 in optimized builds, excluding network and inference, measured median summary time for 50 messages totaling 3,601,450 bytes at 260.23 to 53.77 ms (now bounded samples and background work), 2 MiB SSE parsing with 12-byte deltas at 37.85 to 14.73 ms and 4096-byte deltas at 3.40 to 1.44 ms, and twelve terminal redraws at 18.40 to 8.37–8.51 ms. No live credential test or model download.

Next work includes physical acceptance of speech and library flows, Git mutations and worktree creation, repository-wide language intelligence, cross-process provider pooling, automatic summary retrieval, remote connections, unattended workflows, deep reference comparison and native UI accessibility checks. The existing installer keeps the outgoing bundle under ~/Library/Application Support/Mars/Backups.noindex/Mars.app. The prior backup was separately preserved under prior.m7idii.
