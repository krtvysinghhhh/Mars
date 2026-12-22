# Verification record

Baseline f8f9f262f5411663c636e62ae71d4532fe64b71f reproduced on Linux with 11 Rust, 5 storage and 4 CLI tests. GitHub run 51111126191 showed Ubuntu success and macOS cancelled on recheck. Run 51113890866 at 90cef10 passed both hosted platforms before the Swift app was introduced.

At c2effff the verification script passed formatting, locked Clippy across all targets with warnings denied, debug and release builds, 18 Rust tests (1 download, 11 original integrations, 3 transport/security, 3 recovery), 5 Python storage tests and 7 CLI tests. The 7 CLI tests also passed against the release binary. That is 30 distinct tests.

Run sh scripts/verify.sh. The fault fixture drops the HTTP stream before its terminator. It verifies that a partial draft remains separate. Four independent claimants produced one claim. A link test covers hard and symbolic links. A parser test varies input fragmentation across 19 buffer sizes. Other checks include migration, expiration, project isolation, stale completion, priority, dependency, cancellation, checksum mismatch and HTTP range resume.

Synthetic HTTP, placeholder worker and seeded recovery checks do not establish live provider compatibility or power-loss durability. See PERFORMANCE_REPORT.md for separate real inference. No physical Mac, long soak, leak analysis, signing, network billing or interactive VoiceOver validation has been performed.

Additional release check at c2effff ran python3 scripts/bench_cli.py through all four schema versions with 100,000 records and an integrity check. GitHub run 51115195964 passed Ubuntu at that commit. Pending Mac checks must be read from Actions before accepting a candidate.
