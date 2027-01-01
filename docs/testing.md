# Verification record

> Historical evidence applies to the revisions and environments described below. Recheck open issues against the target build.

## Obsidian Precision · 25 December 2026

Base 88aac6b passed both Ubuntu and macOS jobs on push 51796491208 and PR 51796494051 after queue retries. Initial layout b999a3c passed Ubuntu on push 51802113609 and PR 51802121304. With unchanged Rust binaries, local Linux reruns passed storage 5, CLI 11, vault 18, attachment 3 and client RSS accounting 3, plus Python protocol replay. These are backend regressions only.

RunnerCheck covers width bounds, suggestion parsing, review limits, no-overwrite export and scoped memory. Hosted scripts/mac.sh captures isolated native Workspace content in light and dark with a synthetic conversation. No user profile or model is needed. These images exclude the system titlebar, physical input and Metal inference. See [draft PR checks](https://github.com/krtvysinghhhh/Mars/pull/1/checks) for the exact revision and job outcomes. Verify the ad hoc signature and architecture after extracting the inner development ZIP.

## Desktop development pass · 25 December 2026

Starting revision 558a368. Linux x86_64 with Rust 1.88.0 passed sh scripts/verify.sh after the gateway and vault changes. The suite ran 38 Rust checks (one additional ignored benchmark), 5 storage, 11 CLI, 18 vault, 3 attachment and 3 RSS accounting tests. Total 78 distinct passes plus 29 release repeats. Formatting, Clippy and the Python runner protocol replay passed separately. Swift-only changes require hosted checks.

[Hosted build 51794381252](https://github.com/krtvysinghhhh/Mars/actions/runs/51794381252) passed on a998e51. The next provider editor revision failed Swift compilation in [51794748889](https://github.com/krtvysinghhhh/Mars/actions/runs/51794748889). Revision 9e47692 corrected the escaped key paths. Its Ubuntu push passed while [PR job 160126284576](https://github.com/krtvysinghhhh/Mars/actions/runs/51795447891/job/160126284576) failed once opening a vault during concurrent writes.

The new six-thread disposable vault test passed 24 runs before and 24 after the change, with 48 committed messages and integrity validation per run. The original failure has no confirmed root cause. We now set a busy handler before initial schema access and retry only fast SQLite BUSY or LOCKED opens. A separate check reads a vault across a short exclusive lock. No failed write is replayed. Retain the original multi-process regression.

See [draft PR checks](https://github.com/krtvysinghhhh/Mars/pull/1/checks) for the exact revision. The hosted Swift harness exercises runner operations, route validation and retry after rejected attachments. Actual window interactions and live provider requests are outstanding.

## Prior record

Baseline f8f9f262f5411663c636e62ae71d4532fe64b71f reproduced on Linux with 11 Rust, 5 storage and 4 CLI tests. GitHub run 51111126191 showed Ubuntu success and macOS cancelled on recheck. Run 51113890866 at 90cef10 passed both hosted platforms before the Swift app was introduced.

At c2effff the verification script passed formatting, locked Clippy across all targets with warnings denied, debug and release builds, 18 Rust tests (1 download, 11 original integrations, 3 transport/security, 3 recovery), 5 Python storage tests and 7 CLI tests. The 7 CLI tests also passed against the release binary. That is 30 distinct tests.

Run sh scripts/verify.sh. The fault fixture drops the HTTP stream before its terminator. It verifies that a partial draft remains separate. Four independent claimants produced one claim. A link test covers hard and symbolic links. A parser test varies input fragmentation across 19 buffer sizes. Other checks include migration, expiration, project isolation, stale completion, priority, dependency, cancellation, checksum mismatch and HTTP range resume.

Synthetic HTTP, placeholder worker and seeded recovery checks do not establish live provider compatibility or power-loss durability. See docs/performance.md for separate real inference. No physical Mac, long soak, leak analysis, signing, network billing or interactive VoiceOver validation has been performed.

Additional release check at c2effff ran python3 scripts/bench_cli.py through all four schema versions with 100,000 records and an integrity check. GitHub run 51115195964 passed Ubuntu at that commit. Pending Mac checks must be read from Actions before accepting a candidate.

## Native integration checkpoint

At 2cfcb4c23fd1e9a4fff804fb4709ce82d9bcce03 on Linux x86_64, sh scripts/verify.sh passed rustfmt, locked Clippy with warnings denied, debug and optimized builds, 22 Rust tests, 5 Python storage checks and 10 CLI tests. All 10 CLI tests passed again in release mode. This gives 37 distinct tests.

New cases cover scoped history, incomplete pairs, byte limits, role mapping, prompt-only defaults, temporary sends, model lists and JSONL export. The Python server from tests/runner_check.py was also exercised against the Linux release helper using a temporary subprocess driver. Streaming, termination, partial draft inspection, discard and export passed. The Swift entry point requires macOS and is excluded from this count.

Hosted run 51218260960 at 4bb9d71 passed both jobs including Swift compilation and bundle verification. The newer script exercises Runner against a real packaged-equivalent CLI in target/release, with no Keychain or UI interaction. Check Actions for that separate result. No physical Mac was available.

## Private storage checkpoint

Tested code revision 07b65fd97e85ed9d7f95fc50ac7ee346feaaa29a on Linux x86_64 with Rust 1.88.0. Run sh scripts/verify.sh from the repository root.

| Check | Result |
|---|---|
| Formatting, locked Clippy with warnings denied, debug and release compilation | Passed |
| Rust | 24 passed |
| Python SQL fixtures | 5 passed |
| CLI workflows | 10 passed, 10 repeated in release |
| Vault workflows | 10 passed, 10 repeated in release |
| Encrypted loopback protocol | Passed separately in release |

The 49 distinct tests exclude repeat runs and the additional Python protocol driver. The latter exercises private framing, model listing, Unicode streaming, usage separation, cancellation, draft inspection, discard and encrypted export. Additional tests cover all supported schema versions, concurrent legacy WAL visibility, committed record selection, termination and retry, invalid keys, partial files, damaged pages, unknown tables, session scope, verified recovery before removal, refusal on outstanding drafts, FTS after migration and live rollback journals. All data was synthetic.

[Checkpoint push 51219394349](https://github.com/krtvysinghhhh/Mars/actions/runs/51219394349) passed the original Swift integration on macOS at b67c03a. The corresponding PR run 51219402888 passed Ubuntu and still had macOS queued at review. Ubuntu passed the encrypted implementation through PR run 51222280044. New Swift changes remain unverified until a corresponding Mac job finishes.

The executor is Linux x86_64 without Xcode, macOS frameworks, Instruments, Keychain or access to the physical M2. No live provider authorization or credentials were used. No results are claimed for power interruption, hardware acceleration, physical memory, live billing, application launch or UI interaction.

## Directory alias regression

A Linux fixture reproduced a mismatch where creation followed a directory alias but subsequent SQLCipher verification refused that path. New vault operations reject noncanonical parents before staging. The Python fixtures resolve their private temporary directory before invoking the app, including on systems where the temporary directory uses a system alias. The alias test also verifies no output was created through the alias. The full follow-up Linux run passed 24 Rust, 5 storage, 10 CLI and 11 vault tests, for 50 distinct tests. All 21 CLI and vault cases passed again in release and the separate protocol driver passed. Checkpoint PR run 51219402888 subsequently passed Ubuntu and macOS, including the earlier Swift runner test. Ubuntu passed every implementation revision through da56a7ad4fbfbbc29f6835dadee998c3670c8870, including push 51223418860 and PR 51223425820. Mac jobs for the encrypted revision remained queued. This supersedes the earlier in-progress status.

## Hosted Keychain coverage

The hosted-only KeychainCheck executable uses a fresh UUID in both Keychain service names. The first process creates a synthetic provider credential and an encrypted vault, stores a preference and backs it up. The second process reopens it, restores the backup and updates the credential. A cleanup process targets only the two disposable entries. Ordinary local builds continue using an injected key. Linux verified the helper sequence with an ephemeral key, script syntax and the non-Mac refusal path. Real Keychain results require a successful hosted macOS run with the additional test enabled. Physical device access and lock-state checks are separate gates.

## Verification update through e1624eb

This section supersedes earlier pending results. The Mac vault fixture failure in run 51221596772 was resolved by the canonical directory fix at da56a7a. Push 51223418860 and PR 51223960183 passed both platforms. Pushes 51224535520 and 51224850868 passed Ubuntu and macOS. Their separate PR runs 51224543223 and 51224859090 passed Ubuntu but macOS was cancelled. No cancellation logs were available to establish why.

Both [push 51350164495](https://github.com/krtvysinghhhh/Mars/actions/runs/51350164495) and [PR 51350180868](https://github.com/krtvysinghhhh/Mars/actions/runs/51350180868) passed both platforms at 8eca018. Mac job 158643547502 logged the Swift runner pass and all three Keychain phases. Direct worker cancellation used a protocol probe. Only the Linux benchmark used actual llama.cpp.

Local Linux x86_64 ran sh scripts/verify.sh at e1624eb. Formatting, Clippy with warnings denied, 29 Rust, 5 storage, 10 CLI, 13 vault and 2 attachment tests passed (59 distinct). The 10 CLI and 13 vault tests passed again in release. The separate release protocol check exercised a loopback model list, stream, cancellation, draft discard, a temporary request with the reviewed copy after file mutation, encrypted export isolation and local worker stop. It does not exercise the SwiftUI dialogs.

Two new migration tests failed before the fix when a foreign message column was silently omitted and a view could replace memory. Both now fail closed with no published vault. The extra-column test also checks the original bytes. Physical device validation, live APIs and production model performance remain open.

The subsequent Linux verification added two RSS tests for descendant classification, missing roots, simultaneous peaks and the decimal threshold. The complete suite passed 61 distinct tests, 23 release repeats and the separate loopback protocol check. A one-second smoke test exercised process listing on a disposable Linux sleep executable named Mars. Neither that test nor the synthetic accounting tests measure the application.

## Temporary chat regression at b52d372

Mac job 158649435588 in PR run 51351907676 received three HTTP 200 chat responses before the assertion at runnercheck.swift line 52. The raw Linux protocol replay reproduced the mismatch after removing the driver's whitespace trimming. The Rust ask command appended a terminal newline to native output after usage reporting. Only the CLI now adds that newline. The original Swift assertion stays in place. A fourth request verifies indentation, Unicode, two model-supplied newlines and separate usage metadata. Both temporary calls remain outside the three-message encrypted export.

The repaired Linux release protocol replay and all ten release CLI tests passed. Two CLI fixtures now close SQLite handles explicitly after their transaction scopes. Hosted validation is tracked in PR #1.

## Sidecar and concurrency regression

All 15 vault cases passed in debug and release on Linux. Before the fix four of six linked sidecar cases permitted appending. After the fix all six were refused. A second test runs twelve concurrent appends followed by four competing backups to one new path. It checks unique IDs, complete source and copy contents, one successful publication, integrity and no leftover staging folders. This case also passed four consecutive extra runs. The full Linux run passed 63 distinct tests and 25 release repeats plus the protocol check.

The original Mac failure also reproduced at f9f928d in push job 158646450959. Linux verification of 66bce42 passed both hosted Ubuntu jobs, the full local suite and the exact native output checks. Run the separate opt-in profile described in docs/performance.md to reproduce the two successful SQLCipher timing runs.

## Credential boundary

The malformed token regression now rejects the append, leaves history empty and omits the synthetic credential from both output channels. Swift runner tests also check rejection of a provider mismatch and a token on a storage action before process launch. Linux passed formatting, Clippy, 29 Rust, 5 storage, 10 CLI, 16 vault, 2 attachment and 2 RSS tests (64 total), 26 release repeats and the protocol replay. The separate opt-in encrypted search profile is excluded from that count. Hosted Swift results are tracked in PR #1.

## Confirmed hosted repair at 5f6af94

[Push 51360437266](https://github.com/krtvysinghhhh/Mars/actions/runs/51360437266) passed macOS and Ubuntu. Mac job 158678994603 completed the SwiftUI build, original temporary reply assertion, whitespace and usage checks, credential rejection, cancellation and Swift runner integration. Keychain create, reopen and cleanup passed. No ResourceWarning appeared in that log. This job predates the cross-window and multi-variant tests.

Additional Linux probes passed 10 native and 10 terminal streams with fragmented Unicode and intentional trailing newlines. An independent 10,000-row synthetic exercise killed backup and restore after staging exceeded 1 MB. Each attempt preserved the source checksum, published no partial destination, and left no readable marker in staged files. Each retry verified and recovered message 10,000. These probes did not simulate hardware power loss.

## Variant and worker checks

After Clippy identified a redundant unit expression, the corrected Linux suite passed 65 tests and 26 release repeats plus the protocol check. The selector tests exercise context and memory limits, shape mismatch, unknown formats, candidate count and preference order. The protocol fixture checks that the selected index and quantization match. Swift checks also exercise clearing a failed selection and refusing a second direct worker until the first exits. Refer to the commit-specific Mac job before crediting those Swift checks. Five Linux CPU generation runs completed on the tiny fixture.

## Timeline operation and export pre-check

A bounded `timeline` store operation now returns the newest page of full message bodies (≤50 messages, ≤4 MiB total, each body ≤256 KiB with a truncation flag) in one helper call, replacing the preview-only `page` operation for UI rendering. Plaintext export now refuses oversize bodies before creating the destination file instead of failing midway. Both behaviors have regression tests (`timeline_bounds_and_scope`, `export_refuses_oversize_before_creating_file`); the full local suite passes with 32 Rust tests plus storage, CLI, vault, attachment, RSS, release repeats, and the protocol check.

## Encrypted search profile path and M2 evidence

The opt-in 100,000-row SQLCipher profile initially failed on this macOS host because it assumed the test executable lived exactly two directories below the release directory. Cargo placed this package's test executable under `target/release/build/.../out`, so the computed helper path did not exist. The profile now searches its executable's ancestors for the built `mars-core` binary. After the change, the release profile passed on Apple M2/macOS 27.2.1 with 30 queries and an end-to-end helper check for every query. Raw measurements are in `reports/encrypted-search-macos.json`; detailed limits are in `docs/performance.md`. This opt-in test is not included in the headless suite count above.

## CI recovery from 936f6a2

Push 51393609241 failed Ubuntu and Mac formatting on src/store.rs. PR 51393625616 failed Ubuntu at that same step and cancelled the Mac job. Formatting revealed a second failure under the pinned Rust 1.88 Clippy type-complexity lint. A named session tuple preserves the existing IPC shape. Local Linux verification passed formatting, Clippy, 33 Rust tests, 5 storage, 10 CLI, 16 vault, 2 attachment and 2 RSS tests, 26 release repeats and the separate protocol replay. The opt-in profile remains excluded from these counts.

## Local endpoints and conversation regression suite

At the native routing update the complete Linux verification passed 34 Rust tests, 5 storage, 10 CLI, 16 vault, 2 attachment and 2 RSS tests. The profile test is opt-in. All 26 CLI and vault repeats in release passed, plus the framed loopback replay. New coverage checks title generation, original message preservation and project-scoped branching. Swift checks cover endpoint parsing, whitespace and split Unicode, timeline and search decoding, review branches, usage retention and stale completion rejection. Check the matching GitHub macOS job separately.

The optional test below uses two fresh local llama.cpp b5401 CPU processes sequentially with the same existing stories260K GGUF on Linux. It passed model discovery, streamed completion, encrypted timeline checks after switching servers (two then four messages), history opt-in, vault verification and process cleanup. The first experiment received HTTP 503 immediately after successful catalog discovery. The test now waits for server health before sending any prompt. It never retries a chat automatically.

    cargo build --release --locked
    python3 tests/llama_smoke.py /absolute/path/to/llama-server /absolute/path/to/trusted.gguf

This is a real CPU protocol check with a tiny fixture. It provides no Qwen, Bonsai, M2, Metal or physical UI result.

## Renderer and resource accounting

Linux verification passed 70 distinct automated tests including three RSS checks, 26 release repeats and the native protocol replay. The two-port llama.cpp CPU smoke test passed again. Shell syntax passed for profile_macos.sh. Swift harness additions exercise unfinished code fences, pipe tables, mathematical substitutions, bounded fallback and clearing deleted conversation matches. These require a successful hosted Mac run. Physical rendering, accessibility and launch measurements remain open.

## Local discovery and provider settings

Hosted push runs [51593232653](https://github.com/krtvysinghhhh/Mars/actions/runs/51593232653) and [51594111149](https://github.com/krtvysinghhhh/Mars/actions/runs/51594111149) passed Ubuntu and macOS at 8a97b4a and 07b3e8f respectively. These runs precede renderer and catalog changes.

The local catalog revision passed Linux formatting, Clippy with warnings denied, 34 Rust tests (one optional benchmark ignored), 5 storage, 11 CLI, 16 vault, 2 attachment and 3 RSS tests. Total 71 plus 27 release repeats, a framed replay including catalog and planning, and two loopback llama.cpp CPU server runs. Tests cover over-limit results, links, hidden entries, a FIFO, executable non-invocation and known vocabulary-only fixtures. Scanning the existing development tools found stories.gguf and llama-cli and reported partial traversal. The scan initially included 16 vocabulary files before the filter. Native UI and Keychain checks require the matching Mac job.

## Project and task review

The Linux suite passed 72 distinct tests (34 Rust, 5 storage, 11 CLI, 17 vault, 2 attachment and 3 process accounting) plus 28 optimized repeats and protocol replay. The separately opted-in 100,000-message encrypted profile also passed. The new vault test creates two projects without sessions, checks invalid identifiers, saves a preference and research source, bounds task previews, verifies cross-project denial and confirms cancellation events. Swift harness cases exercise presentation and task operations. See current hosted checks for their result.

## Canonical local directory regression

At 565acaf the hosted Mac build reached runnercheck.swift line 125 and failed the catalog membership check. The Rust walker requires a canonical POSIX root. Foundation can present /private/var via /var. The native picker now sends realpath output and leaves the Rust no-follow policy intact. The harness checks the exact physical model and executable paths for both the temporary directory and a directory alias, rejects traversal through the inner link and clears stale results after a missing folder. Swift checks require the new hosted run.

## Physical acceptance checkpoint 2026-12-24

`sh scripts/verify.sh`, `cargo clippy --locked --all-targets -- -D warnings`,
`cargo fmt --check` and `sh scripts/mac.sh` all pass on the physical M2 at this
checkpoint. New regression coverage: conversation `rename` (scoped, normalized,
blank-refused) in Rust and RunnerCheck; dead-loopback provider failure surfaces
`errorText`; the dropped timeline-load race is covered by the queued
`pendingTimeline` drain (code-verified, physical recheck reserved). The
single-instance 60-minute soak is NOT complete (see reports/macos.md).

## Native profiling

    sh scripts/mac.sh                 # app build + RunnerCheck + hosted-only KeychainCheck gate
    sh scripts/profile_macos.sh       # footprint, descendant RSS, Instruments guidance
    python3 scripts/client_rss.py <Mars PID> --seconds 60   # idle / chat / streaming scenarios

Then record in reports/macos.md: cold/warm startup, idle 5/30 min footprint and
CPU, repeated navigation retained growth, long-conversation (1k/10k/100k messages via the
bounded `timeline` operation), window close/reopen leaving no helpers, sleep/wake, and a
VoiceOver/keyboard-only pass (docs/accessibility.md gates).

## Native verification

### Operating notes

- The native media picker stages up to four originals with an 8 MiB per-file limit and 12 MiB total. Claude PDF input needs explicit PDF capability, an input or context limit, and an unencrypted document of up to eight pages. The budget reserves 32,768 tokens per PDF, 4,096 per Claude image and 8,192 per other image. These are planning allowances. Use Attach to review extracted text locally when original input is unsupported. Direct image and PDF staging is separate from Vision OCR.
- In Marsian, opt in to the review queue while the app is open. A separate worker checks every 30 seconds and receives wake notifications. One-time, fixed interval and wake rules store absolute times with a display zone. Intervals do not track daylight-saving wall-clock shifts. Skip or coalesce missed runs. A transaction prevents duplicate enqueueing across windows. Review leases expire after five minutes. Retry explicitly up to the configured ceiling of three. A review does not start a model, command, MCP tool or background daemon. Removing a schedule preserves history. Verify existing effects before retrying. Back up the encrypted vault before opening with schema 7. Older builds may refuse a migrated vault.
- Build in a clean, unsynced checkout. Finder metadata in a synced Documents tree can invalidate a freshly signed bundle. From the repo root use `git archive HEAD` extracted to a private temporary directory and run `sh scripts/verify.sh`, then `sh scripts/mac.sh` there. Check `codesign --verify --strict --deep target/Mars.app` and `python3 tests/install.py` on disposable copies. The runner test requires loopback. The ad hoc archive is for local development. No live installation or replacement was performed.
- Resume with a network-enabled checkout. Fetch and compare the remote branch, reconcile any divergence without force-pushing, and push the reviewed development commits. Repeat hosted checks, disposable Keychain tests and the physical protocol workload. Production signing, notarization and publication remain separate decisions.

---


### Reproduction

Run `sh scripts/verify.sh` and `sh scripts/mac.sh` on a Mac. The latter builds target/Mars.app and the isolated runner. Use the provider editor in Settings or the model popover. Choose a destination explicitly if the key is ambiguous. Connect tries only that destination. Offline saving is separate. A catalog can be public and never establishes billing or inference access. OpenRouter additionally checks /api/v1/key. Each slot's snapshot is stored under the provider Keychain service, capped at 512 KiB and bound to the credential. A rejected cache write leaves discovery session-only. Legacy keys are Primary. No remote revocation is attempted.

The native request is a length-prefixed JSON array beginning with mars.v1 or mars.v2 and a destination (empty for no credential). In v2 contiguous validated options (`--effort=`, `--limits=`, `--images=`) come first. After the header, binary secrets are followed by a 4-byte length-prefixed prompt and, in v2, up to four `[type][4-byte length][bytes]` image frames. Legacy v1 callers append raw prompt bytes and remain supported. Direct llama-cli retains its separate raw-prompt channel. Local loopback rejects credentials.

**Mandatory physical Bonsai gate**. Verify the existing patched server's loaded model first. On that Mac run `target/release/runner-check --bonsai "$BONSAI_PORT" bonsai-9b` using its actual numeric port and served ID. This submits a short haiku request through the Workspace composer to that loopback server with a disposable encrypted vault, then reads back both turns using another helper. Confirm the identity of the server and model independently. The fixture suite never satisfies this gate. No OpenCode changes or missing-shard downloads.

### Unfinished work

- Recheck the head's hosted push and PR checks. Keep native integration, cross-process Keychain tests and failure cases green. Run real authorized provider tests only with explicit account and charge approval. Verify hot switching, cancel, history and relaunch on hardware.
- Live tool-capable provider acceptance, broader authentication, image-aware token accounting, semantic context summarization and live multimodal verification remain open. Do not infer support from raw catalog flags.
- Physical access is required for the fresh Bonsai run, the bounded five-minute soak replacement, VoiceOver, sidebar and multi-window interactions, Instruments and aggregate non-inference footprint below 100 MB. Report client, helper and model measurements separately. Qwen 35B is incomplete. Do not fetch another shard without approval.

### Earlier measurements

4. **MCP and schedules** · The same commits connect `src/mcp/protocol.rs`, `src/store/automation.rs`, `src/store/vault.rs` and native controls. Configure a trusted server per project using a public HTTPS URL, loopback HTTP or an absolute macOS stdio executable and JSON argument array. Never put secrets in the URL or arguments. Discovery supports the 2026-07-28 metadata path and negotiated legacy sessions. Requests have a 15-second deadline and 2 MiB response ceiling. Resources and prompts require a separate preview and are untrusted text. The caller never opens a server-supplied file URI. External calls require approval and a recheck of configuration and policy. No MCP OAuth or full third-party compatibility claim. Only use trusted local executables. A configuration digest cannot guarantee immutable server behavior.

Model Hub (`src/hub.rs`) searches Hugging Face with real published metadata (unknown fields stay unknown), shows size/SHA-256/parameter estimates from `?blobs=true`, computes hardware compatibility in Rust (weights + KV heuristic + 1.2GB reserve vs. physical RAM and free disk), and downloads through the existing checksum-pinned resumable downloader, now following at most three revalidated redirects to `*.huggingface.co`/`*.hf.co` hosts. Verified end-to-end on 27 Dec: discovered `bartowski/SmolLM2-135M-Instruct-GGUF`, downloaded the 88,202,080-byte Q2_K file (checksum verified), resumed a seeded 20MB `.partial` to completion, planned it (`gguf-plan`: llama, ctx 2048, estimate 672,258,912 bytes), and streamed genuine inference through Mars's `gguf-stdin` after updating its flags for llama.cpp 1.1.1 (`--single-turn`, symlinked `llama-cli` accepted). The verified file is registered in the app's Models folder for immediate Use. Pause is stop-and-resume-from-partial; cancel deletes the partial only after confirmation.

**Still unverified:** physical GUI interaction (sidebar drag feel, VoiceOver, popover presentation), Marsian conversation against a credentialed provider, model-drafted plugin generation, gated-model downloads, aggregate 100MB active footprint, and CI for this head at last check. The pre-existing incomplete GGUF in the Hugging Face cache was left untouched.

**Still unverified:** Gemini and all other authenticated cloud discovery/inference (no provider credentials were present); OpenRouter browser sign-in completion; physical UI, VoiceOver, interactive resizing and soak; aggregate 100 MB active-app footprint; GitHub Actions for `07954b6` were still queued/in progress at last check (prototype `test` already SUCCESS). Compilation and fixtures are not provider acceptance.

No `dev.mars.provider` accounts were visible to Security.framework (status -25300). Gemini and other authenticated discovery, selection, switching and streaming remain unverified. Public catalogs and loopback are not substitutes. With `293ba04` the installed helper streamed the cached Qwen3.5-2B MLX 4-bit model offline: first chunk at 2,861 ms, SIGTERM to exit 39 ms; next request succeeded (six pipe chunks, first at 2,699 ms, exit 210 ms later). This is not a GUI latency measurement.

The empty conversation now has the personalized heading, original mark and bottom composer. Refined hit areas, send contrast and tooltips. An offscreen SwiftUI test process (no inference or helpers) sampled 34,603,920 bytes physical footprint idle and 41,812,904 / 44,073,896 / 44,843,944 bytes with 1,000 synthetic messages at light 920×620, dark 1280×840, then light 920×620. These are samples, not peaks. No visible window was opened. Physical appearance, interactive resizing, accessibility, soak and aggregate 100 MB acceptance remain open.

`6cd72d6` adds keyless OpenRouter browsing, not inference authorization. The opt-in Swift probe received 461 public IDs, with no account or capability metadata attached. A ~10 ms `proc_pid_rusage` sample during that request peaked at 14,189,480 bytes combined physical footprint for the headless runner and helper. This does **not** verify the 100 MB aggregate active-app target. No authenticated inference, user vault, or third-party MCP server was used.

**Real inference:** on the M2, a local cached Qwen3.5-2B-MLX-4bit snapshot returned `Mars` for a short prompt via the installed uv mlx-lm environment. One debug-helper exec sample (`/usr/bin/time -l`) took 4.48 s and reached 1,635,731,280 bytes peak physical footprint for the inference process. A separate release sample measured 3,088.6 ms to first visible output, 144.9 ms for the following nine pipe chunks, and 39.1 ms from SIGTERM to wait returning -15. Chunks are not tokenizer tokens. No 100 MB client claim. No app launch, Bonsai retest, paid provider call or live third-party MCP server.

- Started at `a91f4517e4dea4680e6559c7bed24afc0ee56d53`. Push 51814768741 and PR 51814775673 passed on Ubuntu and macOS. Preserve the genuine Bonsai UI conversation documented in reports/macos.md. Its historical 44 MB post-session footprint is not a peak.

- The current working revision adds `mars.v2` for chat and ask. The header carries optional verified model limits (`--limits=`, explicit context/output and capability booleans) and an image count (`--images=`), followed by a length-prefixed UTF-8 prompt and up to four length-prefixed images. `src/context.rs` plans history against an explicit advertised context window using a labelled UTF-8 byte/4 estimate, keeps the newest complete pairs only and fails with a context error rather than truncating the current prompt. Provider usage stays separate from the local estimate. `src/image.rs` stages one explicitly selected PNG, JPEG, WebP or GIF by content sniffing up to 8 MiB; Swift sends nothing until the selected model explicitly advertises `image: true`, and both client and helper reject unknown or absent support. `chat` and `ask` payloads build matching image parts for Chat Completions, Claude, Gemini and Responses. The explicit-image composer button is separate from local OCR/PDF attachment. Verified by Rust tests, `scripts/verify.sh`, `scripts/mac.sh`, the runner check and loopback protocol replay; no live cloud or hardware vision inference was performed.
