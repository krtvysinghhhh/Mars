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
