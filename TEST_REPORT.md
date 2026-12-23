# Verification record

Baseline f8f9f262f5411663c636e62ae71d4532fe64b71f reproduced on Linux with 11 Rust, 5 storage and 4 CLI tests. GitHub run 51111126191 showed Ubuntu success and macOS cancelled on recheck. Run 51113890866 at 90cef10 passed both hosted platforms before the Swift app was introduced.

At c2effff the verification script passed formatting, locked Clippy across all targets with warnings denied, debug and release builds, 18 Rust tests (1 download, 11 original integrations, 3 transport/security, 3 recovery), 5 Python storage tests and 7 CLI tests. The 7 CLI tests also passed against the release binary. That is 30 distinct tests.

Run sh scripts/verify.sh. The fault fixture drops the HTTP stream before its terminator. It verifies that a partial draft remains separate. Four independent claimants produced one claim. A link test covers hard and symbolic links. A parser test varies input fragmentation across 19 buffer sizes. Other checks include migration, expiration, project isolation, stale completion, priority, dependency, cancellation, checksum mismatch and HTTP range resume.

Synthetic HTTP, placeholder worker and seeded recovery checks do not establish live provider compatibility or power-loss durability. See PERFORMANCE_REPORT.md for separate real inference. No physical Mac, long soak, leak analysis, signing, network billing or interactive VoiceOver validation has been performed.

Additional release check at c2effff ran python3 scripts/bench_cli.py through all four schema versions with 100,000 records and an integrity check. GitHub run 51115195964 passed Ubuntu at that commit. Pending Mac checks must be read from Actions before accepting a candidate.

## Native integration checkpoint

At 2cfcb4c23fd1e9a4fff804fb4709ce82d9bcce03 on Linux x86_64, sh scripts/verify.sh passed rustfmt, locked Clippy with warnings denied, debug and optimized builds, 22 Rust tests, 5 Python storage checks and 10 CLI tests. All 10 CLI tests passed again in release mode. This gives 37 distinct tests.

New cases cover scoped history, incomplete pairs, byte limits, role mapping, prompt-only defaults, temporary sends, model lists and JSONL export. The Python server from tests/runner_check.py was also exercised against the Linux release helper using a temporary subprocess driver. Streaming, termination, partial draft inspection, discard and export passed. The Swift entry point requires macOS and is excluded from this count.

Hosted run 51218260960 at 4bb9d71 passed both jobs including Swift compilation and bundle verification. The newer script exercises Runner against a real packaged-equivalent CLI in target/release, with no Keychain or UI interaction. Check Actions for that separate result. No physical Mac was available.
