# Storage recovery and native UI follow-up — December 28, 2026

The screenshots supplied by the owner showed an older installed build. The installed executable SHA-256 was `5ec2ba9961e4f216330980a49ff0281624ffea90c5f1da0255c2bb93b7d1b83c`; the preceding reviewed development build was different. The installed development vault's modification date was December 25, 19:55, before schema 5 was introduced. The code accepted schema 1–7 in validation, but normal encrypted unlock migrated only 5 and 6. The encrypted schema-4 regression now preserves an existing message through migration to 7. This is a concrete candidate explanation for the owner's symptom, not a diagnosis of the encrypted contents of their original vault. No owner Keychain item or vault was deleted, recreated or changed during testing.

- New chat keeps Welcome visible and displays a single separate recovery control when durable storage fails. Retry requests authorization of the existing key; failed unlock never silently creates a replacement vault or enables unapproved temporary chat.
- Sidebar uses text-only Mars, Projects and Files; the Files page lists validated user-selected attachments in the current workspace session, not generated images or general filesystem contents. It deliberately does not retain original file bytes or an unencrypted inventory across restarts.
- The composer picker lists previously authenticated, credential-bound cloud catalogs and successfully discovered local catalogs, with Connect separated from selection. Catalog success is not evidence that a chat request succeeds. Known local servers are rechecked without initiating model downloads; no paid request was made. New connections must use the existing authorization and consent workflow.
- Model detail displays published metadata, individual GGUF sizes, estimated memory fit on this Mac, unknown state where metadata is absent, and a per-file verified-download confirmation. Estimates are not measurements of the model's architecture, runtime or quality; actual download requires verified metadata and explicit confirmation.

## Execution evidence

| Check | Result |
|---|---|
| `cargo +1.88.0 clippy --all-targets -- -D warnings` and newest installed Rust equivalent | Pass, exit 0 |
| Encrypted old-schema upgrade regression (`cargo test --lib` focused vault test) | Pass, original message retained |
| `MARS_BUILD_DIR=<fresh temp directory> sh scripts/mac.sh` | Production native bundle built and signed; offline harness passed, full script stopped at loopback fixture bind (`PermissionError: Operation not permitted`) |
| `target/release/runner-check --offline` | Pass: disposable storage failure/reopen, native image and PDF checks, compatibility estimates, all measured default theme contrasts |
| `target/release/runner-check --snapshots` | Pass: 36 native offscreen fixture captures, 920×620 and 1280×840, light and dark. Welcome, recovery, Files and Models were visually inspected; synthetic examples, not screenshots of the owner's installed app |
| `MARS_BUILD_DIR=<signed build directory> python3 tests/install.py` | Pass: disposable installer rotation, active bundle detection and rollback |
| `codesign --verify --strict --deep <signed build>/Mars.app` | Pass |
| Owner's original vault recovery, live model/chat/tool calls, actual update and keyboard/VoiceOver interaction | Untested; original vault preserved, managed workspace cannot write to owner Applications, no paid/model download consent |

Prior hosted macOS jobs were canceled while waiting for a runner. Qualification of this exact new commit requires hosted checks. No merge or force push.
