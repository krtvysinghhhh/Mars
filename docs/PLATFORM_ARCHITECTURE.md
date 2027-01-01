# Mars Cross-Platform Architecture

Mars uses a **single shared Rust intelligence core (`mars-core`)** paired with independently optimized native desktop frontends:

- **macOS Frontend** (`macos/`): Native SwiftUI + AppKit + Sparkle 2 + Keychain + Apple Vision/PDFKit.
- **Windows Frontend** (`windows/Mars.App/`): Native WinUI 3 + Windows App SDK + C# (.NET 8) + XAML + DPAPI/Credential Manager + ConPTY + Windows.Media.Ocr/Windows.Data.Pdf.
- **Shared Rust Core** (`src/`):
  - Encrypted SQLCipher vault (`src/store.rs`, `src/store/*.rs`)
  - 90-route cloud provider engine (`src/provider/*.rs`)
  - Marsian agent runtime, subagents, checkpoints, MCP, plugins (`src/agent/`, `src/subagent.rs`, `src/mcp/`, `src/plugins.rs`)
  - Git workspace, diffs, worktrees, LSP (`src/workspace/`, `src/git_actions.rs`, `src/lsp.rs`)
  - Local GGUF inference orchestration (`src/local/`)
  - Client-side AES-256-GCM encrypted Firebase sync outbox (`src/sync.rs`)
  - **Platform Abstraction Layer (`src/platform/`)**:
    - `src/platform/fs.rs`: Safe path containment (Unix `O_NOFOLLOW`/`openat`; Windows reparse-point, junction, UNC, reserved-name, and canonical containment), atomic file replacement, cross-platform file locking, and `0600` / user-scoped permissions.
    - `src/platform/process.rs`: Structured argv spawning, environment scrubbing, timeouts, bounded output, and process-tree termination (Unix `setpgid`/`killpg`; Windows Job Objects / `taskkill` tree cleanup).
    - `src/platform/paths.rs`: OS-native application support, cache, and config directories (`~/Library/Application Support/Mars` on macOS, `%LOCALAPPDATA%\Mars` on Windows).

## Frontend–Backend Protocol

Both macOS (`Runner`) and Windows (`MarsBackendClient`) communicate with `mars-core` over local process stdio (never an unauthenticated public network port), passing structured CLI commands + JSON payloads and consuming line-delimited JSON/text streaming events with explicit cancellation and exit-code propagation.
