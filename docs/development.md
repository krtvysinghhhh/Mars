# Development and verification

Use Rust 1.88 with rustfmt and Clippy, Python 3.11+ with FTS5 and a C toolchain. Use Xcode for macOS. Run from a clean checkout. Keep model weights, keys and real data outside the checkout.

    sh scripts/verify.sh
    cargo test --locked --test transport -- --nocapture
    python3 tests/storage.py bench
    python3 scripts/bench_rss.py
    python3 scripts/bench_vault.py
    sh scripts/mac.sh

The last command requires macOS. It also builds a test-only Swift executable outside the bundle and runs tests/runner_check.py with a loopback fixture. Tests use loopback HTTP, temporary files and deterministic SQL fixtures. No cloud credentials or network access are required by the tests after dependencies are cached. Run offline with CARGO_NET_OFFLINE=true. Keep CI and local Rust versions aligned.

The default CLI is a plaintext compatibility path for synthetic data. Native frames and vault operations are described in [private storage](storage.md). The db command takes PATH PROJECT then an operation. Supported forms include create SESSION, read ID, edit ID (text via stdin), branch SESSION NEW AT_ID, flags SESSION PIN_BOOL ARCHIVE_BOOL, page SESSION BEFORE_ID, history SESSION, export SESSION NEW_PATH, find TERM and memories. Task commands include schedule UNIX_SECONDS PRIORITY DEPENDENCY_OR_DASH with description on stdin, claim, events ID, finish ID STATE with outcome on stdin and reap. Reap marks expired leases failed. Run it explicitly. Review state before retrying. A dependency must exist within the same project. There is no background executor.

For Mac validation test local-only mode with outbound connections blocked, cancel a stalled stream, restart after a partial output, confirm project separation and verify Keychain access with disposable test credentials. Measure the release app and all descendants including temporary CLI helpers. Keep these results separate from hosted CI.

Native app engineering: [architecture](architecture.md) · [design system](design.md) · [memory audit](performance.md) · [macOS validation](../reports/macos.md) · [accessibility](accessibility.md). Physical-Mac profiling: `sh scripts/profile_macos.sh` (requires Xcode; reports blocked tools explicitly).


## Provider data

Run `python3 scripts/generate_provider_reports.py --check` after a release build.
Regeneration updates the inventory, parity and capabilities files. Review changes
to the provider list against independent evidence. The live verification JSON is
a historical snapshot. Regeneration never performs a network probe or updates it.
