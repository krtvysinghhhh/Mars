# Unreleased development changes

- 984dbf2 introduced async transport, connection pooling, bounded event decoding, cancellation and descriptor-based previews.
- 90cef10 added scoped editing, draft checkpoints, queue dependencies, lease recovery and CLI commands.
- ba5c019 introduced resumable pinned GGUF transfers.
- cf273d4 added a SwiftUI development workspace, Keychain calls and macOS build checks.
- c2effff added draft ownership checks, dynamic loopback ports and an end-to-end fault fixture.

Run sh scripts/verify.sh. See TEST_REPORT.md for covered cases. No production release has been published.

Development evidence at `c2effff` on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](TEST_REPORT.md) · [Open gates](REMEDIATION_STATUS.md)
