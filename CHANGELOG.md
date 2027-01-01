# Unreleased development changes

- 984dbf2 introduced async transport, connection pooling, bounded event decoding, cancellation and descriptor-based previews.
- 90cef10 added scoped editing, draft checkpoints, queue dependencies, lease recovery and CLI commands.
- ba5c019 introduced resumable pinned GGUF transfers.
- cf273d4 added a SwiftUI development workspace, Keychain calls and macOS build checks.
- c2effff added draft ownership checks, dynamic loopback ports and an end-to-end fault fixture.
- 4bb9d71 added per-send history, temporary chat, keyboard controls and draft discard.
- c7374a1 added bounded first-page model discovery and native selection.
- 22f5468 added private, no-overwrite plaintext transcript export.
- 2cfcb4c moved stream reads off the main actor and added a macOS process integration check.

- 44aa1f5 added SQLCipher storage, transactional migration and verified encrypted snapshots.
- 8ac4b28 wired native vault controls, Keychain and private request framing.
- 40fdb12 added batch indexing and encrypted storage benchmarks.
- 053f8f8 separated reported token counts from chat content.
- 07b65fd added recoverable session removal and refusal on active drafts.

Run sh scripts/verify.sh. See docs/testing.md for covered cases. No production release has been published.

Development evidence at `07b65fd` on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](docs/testing.md) · [Open gates](reports/qualification.md)

## Native integration and recovery

- da56a7a rejects alias parents before staging encrypted copies.
- 9281d41 exercises real disposable Keychain entries across hosted Mac processes.
- f2d1d1f validates remote addresses before provider and model connections.
- 8eca018 adds GGUF context and cache estimates, direct temporary inference and a reproducible Linux benchmark.
- f9f928d adds text attachment review and one-time send approval.
- e1624eb refuses to migrate unrecognized record columns or substituted views.
