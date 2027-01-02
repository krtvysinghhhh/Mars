# Mars for macOS

[All releases](https://github.com/krtvysinghhhh/Mars/releases) · [Installation](../README.md#install) · [Backup guide](backup.md)

These builds run on **Apple silicon Macs with macOS 13 Ventura or later**. All three are previews with ad hoc signatures. Apple has not notarized them, so macOS may block them on first launch.

| Version | What's new | Download | Verify |
| --- | --- | --- | --- |
| [v0.3.1](https://github.com/krtvysinghhhh/Mars/releases/tag/v0.3.1) | Optional Google and GitHub sign-in alongside local access | [Mac ZIP](https://github.com/krtvysinghhhh/Mars/releases/download/v0.3.1/Mars-0.3.1-arm64.zip) | [SHA256SUMS](https://github.com/krtvysinghhhh/Mars/releases/download/v0.3.1/SHA256SUMS) |
| [v0.3.0](https://github.com/krtvysinghhhh/Mars/releases/tag/v0.3.0) | New app icon, Settings artwork and repository branding | [Mac ZIP](https://github.com/krtvysinghhhh/Mars/releases/download/v0.3.0/Mars-0.3.0-arm64.zip) | [SHA256SUMS](https://github.com/krtvysinghhhh/Mars/releases/download/v0.3.0/SHA256SUMS) |
| [v0.2.0](https://github.com/krtvysinghhhh/Mars/releases/tag/v0.2.0) | Chat, coding tools, local profiles and portable exports | [Mac ZIP](https://github.com/krtvysinghhhh/Mars/releases/download/v0.2.0/Mars-0.2.0-arm64.zip) | [SHA256SUMS](https://github.com/krtvysinghhhh/Mars/releases/download/v0.2.0/SHA256SUMS) |

## 0.3.1 · Sign-in options for Mac

You can continue on this Mac without an account or sign in with Google or GitHub. GitHub uses a device code. Firebase sign-in is separate from the local vault and your model credentials.

**Known limitations** — End-to-end cloud sign-in still needs verification. Transferring text size preferences depends on deploying Firestore rules. Terminal clipboard and OCR checks are still open.

## 0.3.0 · A new look for Mars

The app icon, Settings and repository artwork now use the same Mars mark.

## 0.2.0 · Chat and coding in one workspace

This preview brought the chat and coding workspaces into a single Mac app. It added four text sizes, conversation search, local profile exports, project context, Plan and Build modes, diff review, Git inspection, MCP tools and schedules. The optional identity service supports revocable chat sharing.

**Export privacy** — Both `.marsbackup` and JSON account exports can contain unencrypted conversation text. Their checksums detect changes. Provider keys and Keychain items are excluded.

## Verify a download

Download the ZIP and `SHA256SUMS` from the same row. In the folder containing both files, run

```sh
shasum -a 256 -c SHA256SUMS
```

Check that the exact ZIP filename is followed by `OK`. If verification fails, stop and download both files from the same release again.

## Upgrades and rollback

Before an upgrade, quit Mars after making an encrypted vault backup. Keep the original vault key and the previous app. Older builds may reject a newer vault schema. If you roll back, use a compatible backup and restore to a new location.

For source builds, `bash scripts/install.sh` verifies the bundle and preserves a rollback copy under `~/Library/Application Support/Mars/Backups.noindex/`. See the [workspace guide](workspace.md) and [release checks](releasing.md).

<details>
<summary>Development notes from the 0.3.0 candidate</summary>

The following engineering notes describe the development candidate. Some features still require hardware or integration testing. See each published release above for its shipped changes.

- **Unified Model Registry & Settings → Chat Models**: Immediate availability of downloaded GGUF models, bounded GGUF `general.name` header recovery, consistent uppercase model display names, visibility toggles, favorites, and independent defaults (Chat, Marsian, Coding, Planning, Local).
- **Local Inference Reliability**: Persistent `llama-server` / `mlx_lm.server` lifecycle with `/health` HTTP 200 readiness checks, generation-safe idle auto-unload, free loopback port selection, app-exit cleanup, plus direct `llama-completion` GGUF chat fallback.
- **Cloud Provider & Gemini Compatibility**: Catalog-level and UI-level filtering of specialized non-chat models (`antigravity-*`, `deep-research-*`, `computer-use`, `live-*`, `imagen`, `veo`, `tts`, embeddings, moderation), universal reasoning effort, provider failover & backup key rotation, and authorized `/btw` side questions.
- **Keychain & Private Storage Stability**: Replaced the 60-second `VaultKey` cache expiry with a sleep-aware 30-minute sliding session cache and short-TTL Keychain account-name caching intended to reduce recurring `"Private storage unavailable"` prompts during active sessions; physical-Mac validation is still required.
- **Automatic Memory & Private Retrieval**: Structured preference extraction with secret/PII/prompt-injection filtering, forgotten-preference tombstone suppression, budgeted prompt retrieval, owner-only (`0600`) prompt stash and RAG storage, and Unicode / `camelCase` / `snake_case` / CJK tokenization.
- **Coding Workspace, Git Safety & Developer Tools**: Dynamic default-branch detection (`origin/HEAD`), reviewed file-level Git Stage/Unstage preserving user staging, Side-by-Side / Unified Split Diff with aligned hunk line numbers, real PNG annotation compositing, full `WKWebView` browser preview controls, managed Local API Server supervisor, stdio LSP client infrastructure, bounded DAG subagent execution infrastructure, and privacy-preserving project usage statistics; native workspace integration and physical acceptance remain to be verified.
- **Focus & Build Identity**: Suppressed unexpected blue focus rectangles via `marsFocus()` while preserving keyboard navigation and VoiceOver; dynamic version, build number, source commit, build channel, architecture, and local runtime status in **Settings → About**.

</details>
