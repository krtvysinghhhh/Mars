# Mars 0.3.0 (Release Candidate)

Native Apple Silicon macOS AI desktop application and autonomous coding workspace.

## Highlights

- **Unified Model Registry & Settings → Chat Models**: Immediate availability of downloaded GGUF models, bounded GGUF `general.name` header recovery, consistent uppercase model display names, visibility toggles, favorites, and independent defaults (Chat, Marsian, Coding, Planning, Local).
- **Local Inference Reliability**: Persistent `llama-server` / `mlx_lm.server` lifecycle with `/health` HTTP 200 readiness checks, generation-safe idle auto-unload, free loopback port selection, app-exit cleanup, plus direct `llama-completion` GGUF chat fallback.
- **Cloud Provider & Gemini Compatibility**: Catalog-level and UI-level filtering of specialized non-chat models (`antigravity-*`, `deep-research-*`, `computer-use`, `live-*`, `imagen`, `veo`, `tts`, embeddings, moderation), universal reasoning effort, provider failover & backup key rotation, and authorized `/btw` side questions.
- **Keychain & Private Storage Stability**: Replaced the 60-second `VaultKey` cache expiry with a sleep-aware 30-minute sliding session cache and short-TTL Keychain account-name caching intended to reduce recurring `"Private storage unavailable"` prompts during active sessions; physical-Mac validation is still required.
- **Automatic Memory & Private Retrieval**: Structured preference extraction with secret/PII/prompt-injection filtering, forgotten-preference tombstone suppression, budgeted prompt retrieval, owner-only (`0600`) prompt stash and RAG storage, and Unicode / `camelCase` / `snake_case` / CJK tokenization.
- **Coding Workspace, Git Safety & Developer Tools**: Dynamic default-branch detection (`origin/HEAD`), reviewed file-level Git Stage/Unstage preserving user staging, Side-by-Side / Unified Split Diff with aligned hunk line numbers, real PNG annotation compositing, full `WKWebView` browser preview controls, managed Local API Server supervisor, stdio LSP client infrastructure, bounded DAG subagent execution infrastructure, and privacy-preserving project usage statistics; native workspace integration and physical acceptance remain to be verified.
- **Focus & Build Identity**: Suppressed unexpected blue focus rectangles via `marsFocus()` while preserving keyboard navigation and VoiceOver; dynamic version, build number, source commit, build channel, architecture, and local runtime status in **Settings → About**.

## Signing & Notarization

Development builds without a Developer ID certificate are **ad-hoc signed** and not notarized. macOS Gatekeeper will warn on first launch; use Right-click → Open if you trust your local build.

Requires macOS 13.0 or later on Apple Silicon (`arm64`).

## Install & Rollback

From a local checkout on Apple Silicon macOS:

```sh
bash scripts/install.sh
```

`scripts/install.sh` verifies the complete signed bundle (`codesign --verify --strict --deep`), installs to `~/Applications/Mars.app`, preserves a rollback copy in `~/Library/Application Support/Mars/Backups.noindex/Mars.app`, and never modifies user vaults, models, or Keychain entries.

A Homebrew Cask definition is included at `packaging/homebrew/mars.rb` for use with `krtvysinghhhh/homebrew-mars` once a signed release archive and `SHA256SUMS` are published.
