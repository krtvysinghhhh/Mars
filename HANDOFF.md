# MARS engineering handoff · 26 December 2026

Branch `dev/headless-core`, [draft PR 1](https://github.com/krtvysinghhhh/Mars/pull/1). Keep it open. No merge or release.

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

## Reproduction

Run `sh scripts/verify.sh` and `sh scripts/mac.sh` on a Mac. The latter builds target/Mars.app and the isolated runner. Use the provider editor in Settings or the model popover. Choose a destination explicitly if the key is ambiguous. Connect tries only that destination. Offline saving is separate. A catalog can be public and never establishes billing or inference access. OpenRouter additionally checks /api/v1/key. Each slot's snapshot is stored under the provider Keychain service, capped at 512 KiB and bound to the credential. A rejected cache write leaves discovery session-only. Legacy keys are Primary. No remote revocation is attempted.

The native request is a length-prefixed JSON array beginning with mars.v1 and a destination (empty for no credential). A validated optional effort selector comes before the vault and token flags. Binary secrets and the prompt follow the header on stdin. Direct llama-cli retains its separate raw-prompt channel. Local loopback rejects credentials.

**Mandatory physical Bonsai gate**. Verify the existing patched server's loaded model first. On that Mac run `target/release/runner-check --bonsai "$BONSAI_PORT" bonsai-9b` using its actual numeric port and served ID. This submits a short haiku request through the Workspace composer to that loopback server with a disposable encrypted vault, then reads back both turns using another helper. Confirm the identity of the server and model independently. The fixture suite never satisfies this gate. No OpenCode changes or missing-shard downloads.

## Unfinished work

- Recheck the head's hosted push and PR checks. Keep native integration, cross-process Keychain tests and failure cases green. Run real authorized provider tests only with explicit account and charge approval. Verify hot switching, cancel, history and relaunch on hardware.
- Engineering gaps include pagination outside Claude and Gemini, complete authentication and protocol coverage beyond the existing API key adapters, broader capability negotiation, context budgeting, visual multimodal inference, tool UI, isolated execution, MCP and persistent automation. Existing tasks remain manual. Do not infer support from raw catalog flags.
- Physical access is required for the fresh Bonsai run, 60-minute continuous soak, VoiceOver, sidebar and multi-window interactions, Instruments and aggregate non-inference footprint below 100 MB. Report client, helper and model measurements separately. Qwen 35B is incomplete. Do not fetch another shard without approval.
