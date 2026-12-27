# Mars engineering handoff · 27 December 2026

Branch `dev/headless-core`, [draft PR 1](https://github.com/krtvysinghhhh/Mars/pull/1). Keep it open. No merge or release.

## Acceptance evidence · 27 December

**Installed source: `efcfb37e7f9f60a6b2d8e5e8dd833b3dd50a4eaf`.** `bash scripts/install.sh` installed `~/Applications/Mars.app`; recursive comparison against `target/Mars.app`, master logo comparison and strict deep ad hoc signature verification passed. All three binaries are ARM64. Name/display name/executable are `Mars`, identifier `dev.mars.workspace`. Signed rollback: `~/Library/Application Support/Mars/Backups.noindex/Mars.app` (`293ba04`); pre-refinement rollback preserved under `prior.L5AKNV/Mars.app` there. No production relaunch.

`293ba04` corrected a regression in `0c4d25f`: the hex decoder appended 32 bytes to 32 zero bytes. RunnerCheck now covers raw and hex round trips and malformed input. The existing Keychain value was **32 raw bytes**, not a hex string. A noninteractive read and read-only SQLCipher verification of the original default vault passed. An initial temporary copy failed verification; a fresh copy at a canonical path passed with a second independent Keychain read and the final installed helper. Never replace the key or original vault. No live conversation was edited. The final installed helper passed create, append, reopen, edit, search, rename, delete and recovery-backup verification on disposable encrypted data.

Ubuntu push 52034912883 failed on concurrent append (`database is locked`); the same revision's PR Ubuntu job passed. `efcfb37` reserves the writer with bounded retries before any insert, never replaying a write. Six concurrent writers must return exactly IDs 1–48. Local `scripts/verify.sh` passed (77 Rust passed, one ignored; 71 Python executions including release repeats, protocol replay, fmt and Clippy). Native Swift runner, PDF/OCR, image preflight, installer rotation and rollback recovery passed. Focused Semgrep, Gitleaks, Ruff and ShellCheck passed; no SwiftLint findings on changed lines. Hosted `efcfb37` prototype checks passed; headless PR 52035390858 in progress, push 52035386424 queued at last check. Hosted contention and disposable Keychain checks are not confirmed green.

No `dev.mars.provider` accounts were visible to Security.framework (status -25300). Gemini and other authenticated discovery, selection, switching and streaming remain unverified. Public catalogs and loopback are not substitutes. With `293ba04` the installed helper streamed the cached Qwen3.5-2B MLX 4-bit model offline: first chunk at 2,861 ms, SIGTERM to exit 39 ms; next request succeeded (six pipe chunks, first at 2,699 ms, exit 210 ms later). This is not a GUI latency measurement.

The empty conversation now has the personalized heading, original mark and bottom composer. Refined hit areas, send contrast and tooltips. An offscreen SwiftUI test process (no inference or helpers) sampled 34,603,920 bytes physical footprint idle and 41,812,904 / 44,073,896 / 44,843,944 bytes with 1,000 synthetic messages at light 920×620, dark 1280×840, then light 920×620. These are samples, not peaks. No visible window was opened. Physical appearance, interactive resizing, accessibility, soak and aggregate 100 MB acceptance remain open.

## Earlier native product refinement

Source: `0c4d25f` (handoff `44c7076`).

- Gemini model discovery now skips individual rows that lack required identifiers or generation methods instead of failing the whole response with “Malformed provider response.”
- Added hex storage alongside existing raw keys; see the decoder correction above.
- Sidebar cleanup: the Commands row, the divider before search, and the bottom project-folder row and divider were removed.
- Composer cleanup: icon-only controls in the required order, no visible “Image/Attach/Tools/Send” labels, updated placeholder to “Ask Mars anything...”.
- Welcome heading now uses the first name from `NSFullUserName()` (for example, “Welcome, Kartavya.”).
- Attachment OpenPanel explanatory messages were removed.
- Cloud-request banner text and the “History stays local…” line were removed; the contextual send-approval button remains.

## Historical reconciliation from `13915af`

Local `scripts/verify.sh`: 77 Rust tests passed, one manual test ignored, 71 Python test executions including release repeats, and native protocol replay passed. Swift RunnerCheck, PDF/OCR, image preflight and installer regression checks passed, including injected staging and rollback failures. Clippy, Ruff, ShellCheck, focused Semgrep rules and Gitleaks passed. SwiftLint reported 276 findings overall, none on changed lines. Check GitHub Actions for the pushed head separately.

`707ef08` merged `origin/main` (`b8df1e1`) into development. Only README, CONTRIBUTING and SECURITY conflicted. The prototype workflow and original assets remain alongside the native checks and supplied MARS artwork. The old `13915af` Ubuntu job passed; its macOS job was cancelled before any steps ran.

`6cd72d6` adds keyless OpenRouter browsing, not inference authorization. The opt-in Swift probe received 461 public IDs, with no account or capability metadata attached. A ~10 ms `proc_pid_rusage` sample during that request peaked at 14,189,480 bytes combined physical footprint for the headless runner and helper. This does **not** verify the 100 MB aggregate active-app target. No authenticated inference, user vault, or third-party MCP server was used.

MCP now consumes complete SSE events without waiting for disconnect, shares the provider runtime and responds to cancellation during stdio and HTTP waits. Native agent Stop signals the helper to unwind. Loopback replay covered multiline SSE on a held-open connection and interruption during stalled discovery, including socket closure and persisted `interrupted` state. Check for external effects before retrying an interrupted tool; disconnect does not undo remote work.

**Outstanding:** authenticated provider inference and real cursor pagination; user-approved MCP OAuth/Keychain and live server checks; cancellation during actual tool execution, native recovery under contention, live agent progress, full Git status and atomic restore. Physical UI, VoiceOver, soak and aggregate client footprint under active use still need a separate approved session. Historical evidence below is not current acceptance.

## Earlier continuation from `8eda94f`

The command sandbox, per-request approvals, read-only child tasks, selective text restore, context and instructions, MCP settings and MLX adapter are described in [architecture](ARCHITECTURE.md) and [security](SECURITY_REPORT.md). `Load latest run` restores the last report for the session. Select the original model and provider for approval or resume. Only opt in to `AGENTS.md` after reviewing it. Git labels describe HEAD, not repository status. Root instruction snapshots are not copied into ordinary saved user messages.

**Before first use:** keep a verified v5 backup. A v5 vault upgrades transactionally on unlock; the prior app bundle cannot open a v6 vault. Installation alone does not open a vault. Regression tests use disposable keys, projects and folders. Checkpoint restore supports nonempty existing text files, not deletion, empty-file restore or whole-tree revert.

**Real inference:** on the M2, a local cached Qwen3.5-2B-MLX-4bit snapshot returned `Mars` for a short prompt via the installed uv mlx-lm environment. One debug-helper exec sample (`/usr/bin/time -l`) took 4.48 s and reached 1,635,731,280 bytes peak physical footprint for the inference process. A separate release sample measured 3,088.6 ms to first visible output, 144.9 ms for the following nine pipe chunks, and 39.1 ms from SIGTERM to wait returning -15. Chunks are not tokenizer tokens. No 100 MB client claim. No app launch, Bonsai retest, paid provider call or live third-party MCP server.

Chat/Responses currently recognize explicit `has_more` + `last_id` only.

## Provider path

- Started at `a91f4517e4dea4680e6559c7bed24afc0ee56d53`. Push 51814768741 and PR 51814775673 passed on Ubuntu and macOS. Preserve the genuine Bonsai UI conversation documented in PHYSICAL_ACCEPTANCE_REPORT.md. Its historical 44 MB post-session footprint is not a peak.
- `d0024060` introduced the versioned native request envelope and an OpenRouter current-key request before its public catalog. Legacy callers still work. Formatting was fixed in `90b6c845`.
- `90b6c845` added provider-scoped Keychain slots, catalog verification before replacement, account-bound cached model metadata, composer selection and generation state. The old malformed-token test assumed a new history entry. `8d715d76` verifies rejection before mutation, including preservation of an existing message and absence of a draft.
- `8d715d76` also added bounded OpenRouter reasoning options from the selected model's supported_efforts and a physical Bonsai runner. Both Ubuntu and both hosted macOS jobs passed (51894715676 and 51894720026). Linux counts were 43 Rust, 40 Python, 29 release repeats and protocol replay. One manual profiling test was ignored.
- `6f9ded90` groups Keychain account attributes without reading all credentials, retains account slots in favorites and recents, guards against changing an account during a connection check, and tests sensitive authentication headers. Truncated and tool-request endings no longer complete saved turns. An empty temporary stream should fail. See PR checks for run-specific outcomes.

- Hosted macOS push 51895496479 failed on a concurrent encrypted append. The generic private storage failure does not establish the cause. `65c03008` rechecks a stale zero-link sidecar, gives busy/locked opens a longer retry window and raises the four-process test from 12 to 32 distinct appends. User writes are never retried.
- `65c03008` also adds mars-extract. Stage one PDF (text layer), PNG or JPEG (Vision OCR) per operation. Inspect the exact staged text and confirm before sending. There is no raw image upload or OCR for scanned PDF pages. Test malformed images and symlink rejection with prior text retained. The helper has a timeout and input bounds but is not a sandbox.
- `a8aa8f49` adds bounded Claude and Gemini pagination and trailing @file mentions. An explicit file choice is required. /model, /attach, /search, /commands, /temporary, /history, /prompt, /review, /sidebar and /inspector dispatch locally. `add68201` fixes the pagination test formatting gate and checks the exact Keychain credential against per-send approval before native cloud inference.

- Both hosted platforms on push 51896050657 and PR 51896056234 passed at `65c03008`, including the expanded encrypted vault test, PDF extraction, OCR, alias rejection and prior-stage preservation.
- Versioned provider failures now use a JSON object on stderr with version, kind, message and draft. Text deltas stay on stdout. A tool payload fails closed before any arguments in that event reach the UI. The native warning does not offer execution. Check the final branch SHA and run IDs in the PR before relying on this change.

- The tool-stream implementation landed in `4cd30cc0`. `1939871e` fixes its Rust formatting check. Google-format keys require explicit Gemini selection. Perplexity Sonar and Orchestrator use separate account addresses. The latter uses the documented [chat](https://docs.perplexity.ai/api-reference/gateway-chat-completions-post.md) and [models](https://docs.perplexity.ai/api-reference/gateway-models-get.md) paths. No automatic migration or fallback. Legacy Sonar listing is unverified. A public catalog still cannot prove inference authorization. Explicitly incompatible output modalities and disabled chat capabilities are filtered.

- `24be082a` native draft checks now return the turn ID and UTF-8 byte count only. Keep and Discard compare both in the same SQLite transaction. A v3 migrated draft uses zero for its missing turn. Retry opens the existing fork-before workflow to review the original prompt with no automatic resend. A stale or growing draft must reject the action and remain recoverable. Same-length replacement of text within the same turn is not detected. The streaming writer appends monotonically.

- The opt-in `openai-responses` route uses a separate account, the OpenAI models endpoint and [Responses streaming](https://platform.openai.com/docs/api-reference/responses-streaming). [Storage](https://developers.openai.com/api/docs/guides/migrate-to-responses/) is explicitly disabled in each request. Only the selected history is supplied. No previous response ID, remote conversation, tools or automatic retry. Usage is read from the response event. CLI-only environment names for the two new routes are MARS_OPENAI_RESPONSES_KEY and MARS_PERPLEXITY_ORCHESTRATOR_KEY. Native credentials are still explicit Keychain selections.
- Normal sends wait for unfinished drafts to be resolved or branched. Temporary prompts remain independent.

- The current working revision adds `mars.v2` for chat and ask. The header carries optional verified model limits (`--limits=`, explicit context/output and capability booleans) and an image count (`--images=`), followed by a length-prefixed UTF-8 prompt and up to four length-prefixed images. `src/context.rs` plans history against an explicit advertised context window using a labelled UTF-8 byte/4 estimate, keeps the newest complete pairs only and fails with a context error rather than truncating the current prompt. Provider usage stays separate from the local estimate. `src/image.rs` stages one explicitly selected PNG, JPEG, WebP or GIF by content sniffing up to 8 MiB; Swift sends nothing until the selected model explicitly advertises `image: true`, and both client and helper reject unknown or absent support. `chat` and `ask` payloads build matching image parts for Chat Completions, Claude, Gemini and Responses. The explicit-image composer button is separate from local OCR/PDF attachment. Verified by Rust tests, `scripts/verify.sh`, `scripts/mac.sh`, the runner check and loopback protocol replay; no live cloud or hardware vision inference was performed.

## Reproduction

Run `sh scripts/verify.sh` and `sh scripts/mac.sh` on a Mac. The latter builds target/Mars.app and the isolated runner. Use the provider editor in Settings or the model popover. Choose a destination explicitly if the key is ambiguous. Connect tries only that destination. Offline saving is separate. A catalog can be public and never establishes billing or inference access. OpenRouter additionally checks /api/v1/key. Each slot's snapshot is stored under the provider Keychain service, capped at 512 KiB and bound to the credential. A rejected cache write leaves discovery session-only. Legacy keys are Primary. No remote revocation is attempted.

The native request is a length-prefixed JSON array beginning with mars.v1 or mars.v2 and a destination (empty for no credential). In v2 contiguous validated options (`--effort=`, `--limits=`, `--images=`) come first. After the header, binary secrets are followed by a 4-byte length-prefixed prompt and, in v2, up to four `[type][4-byte length][bytes]` image frames. Legacy v1 callers append raw prompt bytes and remain supported. Direct llama-cli retains its separate raw-prompt channel. Local loopback rejects credentials.

**Mandatory physical Bonsai gate**. Verify the existing patched server's loaded model first. On that Mac run `target/release/runner-check --bonsai "$BONSAI_PORT" bonsai-9b` using its actual numeric port and served ID. This submits a short haiku request through the Workspace composer to that loopback server with a disposable encrypted vault, then reads back both turns using another helper. Confirm the identity of the server and model independently. The fixture suite never satisfies this gate. No OpenCode changes or missing-shard downloads.

## Unfinished work

- Recheck the head's hosted push and PR checks. Keep native integration, cross-process Keychain tests and failure cases green. Run real authorized provider tests only with explicit account and charge approval. Verify hot switching, cancel, history and relaunch on hardware.
- Live tool-capable provider acceptance, broader authentication, image-aware token accounting, semantic context summarization and live multimodal verification remain open. Do not infer support from raw catalog flags.
- Physical access is required for the fresh Bonsai run, the bounded five-minute soak replacement, VoiceOver, sidebar and multi-window interactions, Instruments and aggregate non-inference footprint below 100 MB. Report client, helper and model measurements separately. Qwen 35B is incomplete. Do not fetch another shard without approval.
