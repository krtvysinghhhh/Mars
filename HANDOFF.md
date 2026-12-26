# MARS engineering handoff · 26 December 2026

Branch `dev/headless-core`, [draft PR 1](https://github.com/krtvysinghhhh/Mars/pull/1). Keep it open. No merge or release.

## Provider path

- Started at `a91f4517e4dea4680e6559c7bed24afc0ee56d53`. Push 51814768741 and PR 51814775673 passed on Ubuntu and macOS. Preserve the genuine Bonsai UI conversation documented in PHYSICAL_ACCEPTANCE_REPORT.md. Its historical 44 MB post-session footprint is not a peak.
- `d0024060` introduced the versioned native request envelope and an OpenRouter current-key request before its public catalog. Legacy callers still work. Formatting was fixed in `90b6c845`.
- `90b6c845` added provider-scoped Keychain slots, catalog verification before replacement, account-bound cached model metadata, composer selection and generation state. The old malformed-token test assumed a new history entry. `8d715d76` verifies rejection before mutation, including preservation of an existing message and absence of a draft.
- `8d715d76` also added bounded OpenRouter reasoning options from the selected model's supported_efforts and a physical Bonsai runner. Both Ubuntu jobs and the hosted macOS PR suite passed. Linux counts were 43 Rust, 40 Python, 29 release repeats and protocol replay. One manual profiling test was ignored.
- This revision groups Keychain account attributes without reading all credentials, retains account slots in favorites and recents, guards against changing an account during a connection check, and tests sensitive authentication headers. Truncated and tool-request endings no longer complete saved turns. An empty temporary stream should fail. See PR checks for run-specific outcomes.

## Reproduction

Run `sh scripts/verify.sh` and `sh scripts/mac.sh` on a Mac. The latter builds target/Mars.app and the isolated runner. Use the provider editor in Settings or the model popover. Choose a destination explicitly if the key is ambiguous. Connect tries only that destination. Offline saving is separate. A catalog can be public and never establishes billing or inference access. OpenRouter additionally checks /api/v1/key. Each slot's snapshot is stored under the provider Keychain service, capped at 512 KiB and bound to the credential. A rejected cache write leaves discovery session-only. Legacy keys are Primary. No remote revocation is attempted.

The native request is a length-prefixed JSON array beginning with mars.v1 and a destination (empty for no credential). A validated optional effort selector comes before the vault and token flags. Binary secrets and the prompt follow the header on stdin. Direct llama-cli retains its separate raw-prompt channel. Local loopback rejects credentials.

**Mandatory physical Bonsai gate**. Verify the existing patched server's loaded model first. On that Mac run `target/release/runner-check --bonsai "$BONSAI_PORT" bonsai-9b` using its actual numeric port and served ID. This submits a short haiku request through the Workspace composer to that loopback server with a disposable encrypted vault, then reads back both turns using another helper. Confirm the identity of the server and model independently. The fixture suite never satisfies this gate. No OpenCode changes or missing-shard downloads.

## Unfinished work

- Recheck the head's hosted push and PR checks. Keep native integration, cross-process Keychain tests and failure cases green. Run real authorized provider tests only with explicit account and charge approval. Verify hot switching, cancel, history and relaunch on hardware.
- Engineering gaps include provider-specific pagination, complete authentication and protocol coverage beyond the existing API key adapters, broader capability negotiation, context budgeting, image/PDF pipelines, file mentions, tool UI, isolated execution, MCP and persistent automation. Existing tasks remain manual. Do not infer support from raw catalog flags.
- Physical access is required for the fresh Bonsai run, 60-minute continuous soak, VoiceOver, sidebar and multi-window interactions, Instruments and aggregate non-inference footprint below 100 MB. Report client, helper and model measurements separately. Qwen 35B is incomplete. Do not fetch another shard without approval.
