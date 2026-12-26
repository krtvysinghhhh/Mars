# Native macOS architecture

## Current shape

- One SwiftUI app (`macos/Mars.swift`, compiled directly by `scripts/mac.sh`; there is no Xcode project).
- Each action launches the sibling Rust `mars-core` helper with an empty environment.
  Framed requests carry a JSON argv header (≤65,536 bytes), the 32-byte vault key when the
  operation is storage-backed, and at most one provider credential (≤8,192 bytes) when the
  operation is bound to a named provider. Streaming output is read off the main thread and
  published to the UI in snapshots; the final value is decoded from the complete buffer.
- Provider credentials and the vault key live in Keychain (`WhenUnlockedThisDeviceOnly`,
  device-only, non-synchronizable). Direct `llama-cli` runs are serialized across windows by a
  static slot in `Runner` and consume only the raw prompt pipe.
- Storage is SQLCipher (vault) or legacy WAL SQLite (development CLI), migrations 001–004.

## Rust–Swift integration decision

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

## Window model

- `WindowGroup` (multiple windows supported by the scene graph). Per-window state
  (`section`, `project`, `session`) uses `@SceneStorage`; the active vault name is shared
  `@AppStorage` because vault selection is a profile-level choice.
- Layout is a `NavigationSplitView`: sidebar (new conversation, search, sections,
  project/session) and detail. The inspector is a trailing panel created only when toggled on.
- Closing a window fires `onDisappear`, which stops that window's worker. The direct-llama
  slot is static, so a second window cannot start a competing direct worker.

## Known structural limits

- The app still compiles a single-file Swift source via `swiftc`; there is no Xcode project,
  preview/provider infrastructure, or module boundary yet.
- There is no Settings scene; Settings is an in-window section. A real `Settings` scene needs
  shared vault/credential state lifted out of `Workspace`.
- Conversation output is one `ScrollView` + `Text`. Message-level virtualization requires a
  list-backed model fed by the existing paged history operation (50-message pages, 512-byte
  previews) and is not yet implemented.
- No Instruments/Xcode validation has run on this host: only Command Line Tools are installed,
  and the local Swift frontend lacks the SwiftUI macro plugin. Hosted macOS CI is the compile
  gate for Swift changes; physical-Hardware gates remain open (see MACOS_VALIDATION_REPORT.md).

Folder discovery and GGUF planning use the existing framed helper protocol. Results are held in the window's runner and the catalog is cleared on section changes. Direct completion remains a one-shot raw prompt pipe. Each workspace owns a separate runner. A process-wide notification invalidates removed sessions for matching vault and project windows after the recovery operation succeeds.
