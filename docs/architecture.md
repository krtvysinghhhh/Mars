# Mars architecture

The SwiftUI app launches a sibling Rust helper for each operation. The helper owns storage, provider requests and workspace permissions. See [storage](storage.md), [providers](providers.md) and [workspace](workspace.md) for the individual contracts.

## Agent execution and inference

- `Runner` sends agent operations to a short-lived Rust helper. Schema 6 adds an opt-in, pinned root `AGENTS.md` snapshot, last request estimates and per-call prior text for selective restore. Snapshot and restore use versioned projections, including the previous v5 projection. The helper keeps the last two complete session exchanges and earlier recent keyword matches. It drops oldest whole tool exchanges under context pressure, not the current prompt or latest exchange. This is retrieval and eviction, not a model-generated summary.
- A `delegate` call is a child identified by parent run, step and call ID. The SQLite owner claims work before spawning up to two scoped threads per batch. Each uses the parent's model and cancellation flag, no parent history, three turns, four bounded reads and no mutation, MCP, recursion or commands. The parent records the outcome. Crash recovery marks claimed work interrupted rather than resending it. Native activity is a persisted snapshot refreshed at boundaries, not a live event stream.
- Agent edits store a review diff and optional local Git HEAD label without launching Git. A prior nonempty UTF-8 file is checkpointed before writing. Restore checks the original digest, latest file bytes and project policy. It never deletes a created file. This is not index tracking or an atomic multi-file transaction.
- Native local inference supports an optional offline MLX adapter on arm64 macOS. `mlx-stdin` replaces the Rust helper with the explicitly confirmed Python environment using installed `mlx-lm` bindings, not a bundled Swift MLX library. MLX and llama.cpp share the single-worker reservation, raw stdin/streamed stdout, cancellation, pressure notification and 180-second watchdog. No resident inference service. The scan only identifies candidates. Compatibility, 3 GiB weight ceiling, prompt size and tokenizer context are checked on use.
- The MCP sheet manages project servers and exact deny rules. HTTP discovery negotiates tools, propagates a per-connection session header and pages via bounded cursors. Agent approval binds the enabled server configuration. Stdio requires a self-contained executable that runs under the same restrictive macOS profile as agent commands. No OAuth service, remote code download or automatic fallback.

## Window layout

DesignTokens uses dynamic sRGB NSColor providers to support the existing swiftc build. The application uses the supplied full-colour MARS logo from `assets/brand/mars-logo-master.png`, a macOS 13 deployment target, native WindowGroup, encrypted process protocol and short-lived Rust workers. It uses SwiftUI split handles and TextEditor to retain window state and existing focus and drag behavior. It does not add an FFI layer or a resident model daemon. Window defaults are 1280 × 840 with a 920 × 620 floor. The sidebar spans 200–320 pt. The inspector spans 320–560 pt and competes with the sidebar in compact layouts. A 720 pt column includes 40 pt horizontal padding.

The [component inventory](../reports/opencode.md) separates native features from unsupported actions. SwiftUI uses native system chrome, sheets and tab controls. The existing Markdown parser supports a bounded subset of math. Autocomplete recognizes whole composer commands. It does not search arbitrary filesystem paths. Project-scoped titles supplement the command palette. No project is searched implicitly across its isolation boundary.

## Workspace state

Workspace owns window-specific sidebar width and selection. Session actions use the existing helper protocol. Duplicate and project move execute within the encrypted store. Destructive removal asks for a recovery copy. ProviderEditor is shared between Settings and Chat. It uses a local format hint, an explicit Keychain action, and a separate catalog request. Canonical HTTPS gateway bases are Keychain account identifiers. Up to 32 recent saved gateway addresses are listed in preferences. No discovery daemon runs at idle.

The composer stages up to eight reviewed UTF-8 copies. A failed request preserves the staged copies in the current scope for manual review and retry. A successful request clears them. The app sends the approved text with the prompt. See the [feature matrix](../reports/opencode.md) for boundaries.

## Storage and process boundaries

The Development app launches one sibling Rust executable per action. It sends framed commands, transient keys and UTF-8 input over a private pipe, reads output, limits displayed bytes and sends termination on Stop. On macOS the app looks up a single provider credential in Keychain. Each request passes only that selected credential to its worker. The worker never receives the complete app environment.

The Rust static library exports ABI version and memory threshold functions. Swift currently uses the process interface for operations. No persistent XPC or full FFI exists. Each Rust runtime limits provider requests to four concurrent streams and reuses its HTTP client inside that process. The async decoder calls its consumer inline to apply backpressure. Different CLI processes have independent limits. Cancellation checks run every 20 ms during network waits. A blocking consumer can delay them.

The legacy SQLite CLI uses WAL. Native operations use SQLCipher with authenticated pages, rollback journals, memory-only SQLite temporary storage, foreign keys and migrations 001–004. See [storage boundaries](storage.md). The user turn and the draft key share a transaction. A new request cannot claim a session with an outstanding draft. The first streamed content and later snapshots at roughly 500 ms intervals are recoverable. Finalization atomically replaces the draft with an assistant message. Response IDs prevent old workers from closing a replacement turn. Abrupt exit can lose text since the previous checkpoint. No automatic replays.

The local inference command invokes a user-selected executable with a cleared environment and a 180-second timeout. A model is released when the process exits. There is no warm persistent inference service. Crashes of the parent may leave children. Refer to reports/requirements.md for intended future boundaries.

The direct GGUF worker is an exception to command framing. The helper receives public runtime arguments, inherits only the raw prompt pipe and replaces its process image with the approved llama-cli. No vault bytes or provider credentials accompany that command. The native watchdog requests termination after 180 seconds. This does not isolate a malicious executable.

The attachment command takes a directory and basename via framing. Rust reads a bounded snapshot and returns a JSON string. Swift stages that copy in memory and checks the approved value again at send. Only the basename and content travel with the user prompt. A file is never reopened for sending.

## Context budgeting and direct images · 26 December 2026

`chat` and `ask` use the `mars.v2` native envelope: a JSON header may include explicitly advertised model limits and an image count, followed on stdin by a length-prefixed prompt and up to four bounded image frames. The helper validates image content against its header type; the Swift runner stages one explicitly chosen image at a time through the helper and keeps the bytes in memory. Unknown or absent image support fails before any request. The runtime accepts PNG, JPEG, WebP and GIF up to 8 MiB each. Chat Completions, Claude, Gemini and Responses payloads carry inline base64 image parts when the model advertises image input. This is separate from the `mars-extract` text OCR path.

Context planning uses advertised limits only. It reserves output tokens, drops oldest complete history pairs beyond the explicit input budget and reports overflow instead of truncating the current prompt. Reported token counts are UTF-8 byte estimates and never mixed with provider-reported usage. Images are not priced in this estimate. Live visual inference, image-aware accounting and document payloads remain unverified or absent.

## Earlier implementation details (December 2026)

The native architecture is unchanged: SwiftUI/AppKit shell (`macos/mars.swift`),
on-demand Rust helper (`mars-core`, framed `--native` protocol), SQLCipher vault,
Keychain-backed keys, loopback/direct GGUF inference. Additions: project-scoped
`rename` db operation with the same title normalization as automatic titles,
queued timeline loads drained on helper completion, persisted sidebar width
(`sidebarWidth` AppStorage seeds the split-view ideal width), seamless toolbar
presentation (`toolbarBackground(.hidden)`). Functional parity reference:
reports/requirements.md against OpenCode Desktop v2.6.7 `e78283a`.

## Native macOS architecture

### Helper protocol

- One SwiftUI app (`macos/mars.swift`, compiled directly by `scripts/mac.sh`; there is no Xcode project).
- Each action launches the sibling Rust `mars-core` helper with an empty environment.
  Framed requests carry a JSON argv header (≤65,536 bytes), the 32-byte vault key when the
  operation is storage-backed, and at most one provider credential (≤8,192 bytes) when the
  operation is bound to a named provider. Streaming output is read off the main thread and
  published to the UI in snapshots; the final value is decoded from the complete buffer.
- Provider credentials and the vault key live in Keychain (`WhenUnlockedThisDeviceOnly`,
  device-only, non-synchronizable). Direct `llama-cli` runs are serialized across windows by a
  static slot in `Runner` and consume only the raw prompt pipe.
- Storage is SQLCipher (vault) or legacy WAL SQLite (development CLI), migrations 001–004.

### Rust–Swift integration decision

Options considered: (a) keep on-demand helper processes, (b) persistent IPC/helper,
(c) direct FFI via the existing `staticlib` exports.

Evidence on the reference M2 (100,000-message encrypted fixture,
`reports/encrypted-search-macos.json`, commit `5f6af94`):

| Path | Median |
|---|---:|
| Vault unlock (in-process) | 0.503 ms |
| First search on a new connection | 3.138 ms |
| Repeat search on the same connection | 1.679 ms |
| Fresh helper process, end to end | 11.401 ms |

The fresh-helper delta bundles process launch, vault unlock, a cold page cache, and teardown;
it is not a pure launch cost and must not be quoted as one. Even taken at face value it is
~12 ms, far below any human-perceptible threshold for discrete actions, while the helper
model buys process isolation: cleared environment, no inherited credentials beyond the one
selected provider, bounded input/output, and termination on Stop. Direct FFI would put the
vault key and provider credentials in the app process and forfeit that isolation for a
single-digit-millisecond gain. **Decision: keep on-demand helpers.** Revisit only with a
versioned-FFI prototype benchmarked on the same fixture showing a material end-to-end win
without weakening isolation. A persistent helper is rejected for now: it would hold the
unlocked vault open and add lifecycle/supervision surface for little measured benefit.

### Window model

- `WindowGroup` (multiple windows supported by the scene graph). Per-window state
  (`section`, `project`, `session`) uses `@SceneStorage`; the active vault name is shared
  `@AppStorage` because vault selection is a profile-level choice.
- Layout is a `NavigationSplitView`: sidebar (new conversation, search, sections,
  project/session) and detail. The inspector is a trailing panel created only when toggled on.
- Closing a window fires `onDisappear`, which stops that window's worker. The direct-llama
  slot is static, so a second window cannot start a competing direct worker.

### Known structural limits

- The app still compiles a single-file Swift source via `swiftc`; there is no Xcode project,
  preview/provider infrastructure, or module boundary yet.
- There is no Settings scene; Settings is an in-window section. A real `Settings` scene needs
  shared vault/credential state lifted out of `Workspace`.
- Conversation output is one `ScrollView` + `Text`. Message-level virtualization requires a
  list-backed model fed by the existing paged history operation (50-message pages, 512-byte
  previews) and is not yet implemented.
- No Instruments/Xcode validation has run on this host: only Command Line Tools are installed,
  and the local Swift frontend lacks the SwiftUI macro plugin. Hosted macOS CI is the compile
  gate for Swift changes; physical-Hardware gates remain open (see reports/macos.md).

Folder discovery and GGUF planning use the existing framed helper protocol. Results are held in the window's runner and the catalog is cleared on section changes. Direct completion remains a one-shot raw prompt pipe. Each workspace owns a separate runner. A process-wide notification invalidates removed sessions for matching vault and project windows after the recovery operation succeeds.
