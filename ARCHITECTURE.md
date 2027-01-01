# Current architecture

## Agent and inference continuation · 26 December 2026

- `Runner` sends agent operations to a short-lived Rust helper. Schema 6 adds an opt-in, pinned root `AGENTS.md` snapshot, last request estimates and per-call prior text for selective restore. Snapshot and restore use versioned projections, including the previous v5 projection. The helper keeps the last two complete session exchanges and earlier recent keyword matches. It drops oldest whole tool exchanges under context pressure, not the current prompt or latest exchange. This is retrieval and eviction, not a model-generated summary.
- A `delegate` call is a child identified by parent run, step and call ID. The SQLite owner claims work before spawning up to two scoped threads per batch. Each uses the parent's model and cancellation flag, no parent history, three turns, four bounded reads and no mutation, MCP, recursion or commands. The parent records the outcome. Crash recovery marks claimed work interrupted rather than resending it. Native activity is a persisted snapshot refreshed at boundaries, not a live event stream.
- Agent edits store a review diff and optional local Git HEAD label without launching Git. A prior nonempty UTF-8 file is checkpointed before writing. Restore checks the original digest, latest file bytes and project policy. It never deletes a created file. This is not index tracking or an atomic multi-file transaction.
- Native local inference supports an optional offline MLX adapter on arm64 macOS. `mlx-stdin` replaces the Rust helper with the explicitly confirmed Python environment using installed `mlx-lm` bindings, not a bundled Swift MLX library. MLX and llama.cpp share the single-worker reservation, raw stdin/streamed stdout, cancellation, pressure notification and 180-second watchdog. No resident inference service. The scan only identifies candidates. Compatibility, 3 GiB weight ceiling, prompt size and tokenizer context are checked on use.
- The MCP sheet manages project servers and exact deny rules. HTTP discovery negotiates tools, propagates a per-connection session header and pages via bounded cursors. Agent approval binds the enabled server configuration. Stdio requires a self-contained executable that runs under the same restrictive macOS profile as agent commands. No OAuth service, remote code download or automatic fallback.

## Obsidian Precision · 25 December 2026

The reference is the supplied MARS native design guide and engineering handoff. All 15 pairs of screen and HTML files were inspected. Obsidian defines the palette and geometry. Editorial informs reading width and HUD informs monospaced numbers. The repository ships SwiftUI and AppKit only. No prototype HTML, web fonts, network assets or third-party UI dependencies ship in the application.

DesignTokens uses dynamic sRGB NSColor providers to support the existing swiftc build. The application uses the Mars logo from `assets/brand/mars-logo.svg`, with `assets/brand/mars-logo-master.png` as the raster source for Settings and the macOS icon, a macOS 13 deployment target, native WindowGroup, encrypted process protocol and short-lived Rust workers. It uses SwiftUI split handles and TextEditor to retain window state and existing focus and drag behavior. It does not add an FFI layer or a resident model daemon. Window defaults are 1280 × 840 with a 920 × 620 floor. The sidebar spans 200–320 pt. The inspector spans 320–560 pt and competes with the sidebar in compact layouts. A 720 pt column includes 40 pt horizontal padding.

The [component inventory](OPENCODE_PARITY_MATRIX.md) separates native features from unsupported actions. SwiftUI uses native system chrome, sheets and tab controls. The existing Markdown parser supports a bounded subset of math. Autocomplete recognizes whole composer commands. It does not search arbitrary filesystem paths. Project-scoped titles supplement the command palette. No project is searched implicitly across its isolation boundary.

## Desktop development pass · 25 December 2026

Workspace owns window-specific sidebar width and selection. Session actions use the existing helper protocol. Duplicate and project move execute within the encrypted store. Destructive removal asks for a recovery copy. ProviderEditor is shared between Settings and Chat. It uses a local format hint, an explicit Keychain action, and a separate catalog request. Canonical HTTPS gateway bases are Keychain account identifiers. Up to 32 recent saved gateway addresses are listed in preferences. No discovery daemon runs at idle.

The composer stages up to eight reviewed UTF-8 copies. A failed request preserves the staged copies in the current scope for manual review and retry. A successful request clears them. The app sends the approved text with the prompt. See the [feature matrix](OPENCODE_PARITY_MATRIX.md) for boundaries.

## Prior record

Native macOS shell, layout, and the Rust–Swift helper-vs-FFI decision are documented in
[NATIVE_APP_ARCHITECTURE.md](NATIVE_APP_ARCHITECTURE.md); this file records the runtime and
storage contract.

The Development app launches one sibling Rust executable per action. It sends framed commands, transient keys and UTF-8 input over a private pipe, reads output, limits displayed bytes and sends termination on Stop. On macOS the app looks up a single provider credential in Keychain. Each request passes only that selected credential to its worker. The worker never receives the complete app environment.

The Rust static library exports ABI version and memory threshold functions. Swift currently uses the process interface for operations. No persistent XPC or full FFI exists. Each Rust runtime limits provider requests to four concurrent streams and reuses its HTTP client inside that process. The async decoder calls its consumer inline to apply backpressure. Different CLI processes have independent limits. Cancellation checks run every 20 ms during network waits. A blocking consumer can delay them.

The legacy SQLite CLI uses WAL. Native operations use SQLCipher with authenticated pages, rollback journals, memory-only SQLite temporary storage, foreign keys and migrations 001–004. See [storage boundaries](PRIVATE_STORAGE.md). The user turn and the draft key share a transaction. A new request cannot claim a session with an outstanding draft. The first streamed content and later snapshots at roughly 500 ms intervals are recoverable. Finalization atomically replaces the draft with an assistant message. Response IDs prevent old workers from closing a replacement turn. Abrupt exit can lose text since the previous checkpoint. No automatic replays.

The local inference command invokes a user-selected executable with a cleared environment and a 180-second timeout. A model is released when the process exits. There is no warm persistent inference service. Crashes of the parent may leave children. Refer to SPEC.md for intended future boundaries.

Historical development evidence at `c2effff` on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](TEST_REPORT.md) · [Open gates](REMEDIATION_STATUS.md)

The direct GGUF worker is an exception to command framing. The helper receives public runtime arguments, inherits only the raw prompt pipe and replaces its process image with the approved llama-cli. No vault bytes or provider credentials accompany that command. The native watchdog requests termination after 180 seconds. This does not isolate a malicious executable.

The attachment command takes a directory and basename via framing. Rust reads a bounded snapshot and returns a JSON string. Swift stages that copy in memory and checks the approved value again at send. Only the basename and content travel with the user prompt. A file is never reopened for sending.

## Context budgeting and direct images · 26 December 2026

`chat` and `ask` use the `mars.v2` native envelope: a JSON header may include explicitly advertised model limits and an image count, followed on stdin by a length-prefixed prompt and up to four bounded image frames. The helper validates image content against its header type; the Swift runner stages one explicitly chosen image at a time through the helper and keeps the bytes in memory. Unknown or absent image support fails before any request. The runtime accepts PNG, JPEG, WebP and GIF up to 8 MiB each. Chat Completions, Claude, Gemini and Responses payloads carry inline base64 image parts when the model advertises image input. This is separate from the `mars-extract` text OCR path.

Context planning uses advertised limits only. It reserves output tokens, drops oldest complete history pairs beyond the explicit input budget and reports overflow instead of truncating the current prompt. Reported token counts are UTF-8 byte estimates and never mixed with provider-reported usage. Images are not priced in this estimate. Live visual inference, image-aware accounting and document payloads remain unverified or absent.

## Acceptance checkpoint 2026-12-24

The native architecture is unchanged: SwiftUI/AppKit shell (`macos/mars.swift`),
on-demand Rust helper (`mars-core`, framed `--native` protocol), SQLCipher vault,
Keychain-backed keys, loopback/direct GGUF inference. Additions: project-scoped
`rename` db operation with the same title normalization as automatic titles,
queued timeline loads drained on helper completion, persisted sidebar width
(`sidebarWidth` AppStorage seeds the split-view ideal width), seamless toolbar
presentation (`toolbarBackground(.hidden)`). Functional parity reference:
FEATURE_PARITY.md against OpenCode Desktop v2.6.7 `e78283a`.
