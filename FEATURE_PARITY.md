# OpenCode Desktop parity matrix

Reference: `anomalyco/opencode` v2.6.7, commit
`e78283a2217c8c7501c5b45a4687ab1781f8e8c2` (2026-12-22, MIT). The upstream Desktop in
that tag is a native Rust application (`packages/desktop`, crates `opencode-ui`,
`session-view`, feature crates under `packages/desktop/features`). Mars was compared
functionally against it; no upstream code, assets or architecture were copied. Mars
remains SwiftUI/AppKit + Rust core with encrypted SQLCipher storage.

Statuses: complete = implemented and regression-tested headlessly; partial = implemented
with known limits; missing = not implemented; blocked = needs credentials, signing,
hardware models or approval; incompatible = out of scope for a private native chat app.

| Area | Upstream source | Mars implementation | Status | Evidence / notes |
|---|---|---|---|---|
| App shell, sidebar + detail | `apps/desktop/src/shell/view/sidebar.rs`, `tabs/` | `NavigationSplitView` in `macos/Mars.swift` | partial | Resizable 220–300 pt, width persisted via `@AppStorage("sidebarWidth")` (2026-12-24); drag persistence needs the reserved physical pass |
| Title bar / chrome | `shell/view/titlebar/` | `HiddenWindowTitle` modifier | partial | Title removed and toolbar material hidden (`.toolbarBackground(.hidden)`) for a seamless top bar; exact pixel blend is in the reserved physical pass |
| Sessions list | `shell/tabs/sections/sessions.rs` | Sidebar conversation list, newest first, archived group | complete | `sessions` op + `RunnerCheck` |
| Pin / archive sessions | `shell/tabs/pins.rs`, session menu | Context menu Pin/Unpin, Archive/Unarchive | complete | `flags` op; covered by Rust + runner tests |
| Rename session | keymap `command.session.rename` | Context menu Rename… with alert | complete | New `rename` op (2026-12-24); normalization mirrors auto-titles; Rust + runner tests |
| Remove session with recovery copy | session menu | Context menu / Settings destructive flow | complete | Encrypted recovery copy verified before removal (existing) |
| Session search (FTS) | `features/find`, `crates/opencode-search` | Sidebar search → `find` op, match list | complete | RunnerCheck find + dismissal (`resetScope` clears matches) |
| Command palette | `crates/opencode-ui/src/palette.rs`, `shell/view/palette_sync.rs` | Cmd+K sheet (sections, new conversation, toggles) | partial | Verified physically 2026-12-24; no fuzzy command search beyond the fixed list |
| Keyboard shortcuts | `crates/opencode-ui/src/keymap/` (~40 commands) | Cmd+N/K/F/,/1–4, Cmd+Option+S/I, Cmd+Return, Escape | partial | Core map covered; upstream-only commands (agent cycle, message prev/next, model variant cycle) have no Mars equivalent |
| Streaming chat | `crates/session-view`, runtime | SSE streaming in `Runner`, throttled snapshots ≥120 ms | complete | Loopback fixture + Bonsai server streams; cancel → recoverable draft |
| Cancellation / stop | `command.prompt.stop` | Stop button + Escape; drafted partials recoverable | complete | RunnerCheck stop→draft→discard |
| Markdown / code / tables / math | `timeline-extras`, code view crate | Bounded `MessageBlock` renderer, links stripped, syntax tint | complete | Physical screenshots 2026-12-24; RunnerCheck parse cases |
| Edit / regenerate / branch | `command.session.branch.choose`, review | “Edit in new branch…” / regeneration review on user messages | complete | RunnerCheck fork-before + branch flows |
| Attachments | `composer-input/src/attachments` | Text-file attach with review-before-send dialog | partial | Text only; no images, drag-and-drop or previews beyond the reviewed copy |
| Slash commands / suggestions | `composer-input/src/slash`, `suggestions` | None | missing | Composer has no slash-command or mention autocomplete |
| File mentions (@) | `features/mentions` | None | missing | — |
| Prompt history | `composer-input/src/prompt_history.rs` | None (per-session drafts persist server-side) | missing | Drafts survive via `draft` op; up-arrow history absent |
| Model selection | providers/models pages | Searchable popover, recents, custom loopback port (`local:<port>`) | complete | RunnerCheck route parsing; physical popover check 2026-12-23 |
| Provider management | `features/settings/src/pages/providers` | Provider picker + Keychain credentials in Settings | partial | No per-provider discovery UI beyond Fetch models; cloud keys via Keychain only |
| Local inference (GGUF direct) | runtime servers | `gguf-stdin` worker, `gguf-plan/select`, loopback servers | complete | Bonsai 9B via patched llama-server (Metal MTL0): decode ≈20 tok/s, warm TTFT 0.31 s (2026-12-24, server-side timings) |
| Model catalog discovery | servers/pages | Folder scan (`local-catalog`), canonical-path rules | complete | RunnerCheck catalog incl. alias rejection |
| Settings: storage/vault | settings pages | Verify/backup/restore, vault picker | complete | Runner + CLI vault suites |
| Settings: project | projects pages | Project create/open/list in Settings + sidebar scope | complete | `open-project`/`projects` ops |
| Settings: appearance/themes | `pages/appearance.rs`, `theme_picker` | System light/dark only | partial | Semantic tokens adapt; no theme picker (deliberate) |
| Settings: shortcuts page | `pages/shortcuts.rs` | Documented map in DESIGN_SYSTEM.md | missing | No in-app shortcuts editor |
| Settings: notifications | `features/notifications` | None | missing | No notification permission or surface |
| Settings: MCP / plugins / extensions | `features/mcp*`, `pages/extensions` | None | incompatible | Mars has no plugin/MCP runtime by design |
| Agents / subagents | `features/subagents`, roles page | Tasks section with queued review items (no execution) | partial | Agent execution is not implemented; tasks never execute |
| Code section / review | `features/review`, workspace tools | Restricted preview section | partial | No indexing, editing or isolated execution |
| Terminal | `features/terminal-surface`, `crates/terminal` | None | incompatible | Native chat scope |
| Browser pane / office preview | `features/browser`, `features/office` | None | incompatible | No WebView by design |
| Dictation | `features/dictation` | None | missing | — |
| Automations / inbox / tips | `features/automations`, `inbox`, `tips` | Tasks queue only | partial | No recurring automation surfacing |
| Updater | `features/updater`, `update-delta` | None | blocked | Needs signing identity + release approval |
| Diagnostics | `features/diag`, `docs/diagnostic-capture.md` | Inspector (provider/model/activity/usage) | partial | No diagnostic capture/export flow |
| Memory reclamation / hibernation | `shell/memory_reclaim.rs`, `tab_hibernate.rs` | On-demand helpers exit after each op; no resident worker | partial | Idle = app only (measured 2026-12-23: 43 MB footprint); no tab hibernation concept (single window) |
| Multiple windows | `features/windows`, tabs model | Single `WindowGroup` window | partial | Multi-window state isolation is untested; SceneStorage scopes session/provider per window |
| Accessibility | ui crate a11y, keymap | Labels on all icon controls, hidden shortcuts excluded | partial | No VoiceOver pass yet (see ACCESSIBILITY_REPORT.md) |
| i18n | `crates/opencode-i18n` | English only | missing | — |

## Notable Mars-only strengths vs upstream

Encrypted-at-rest vault with per-operation helper processes, bounded timeline pages
(50 messages / 4 MiB), credential binding checks before process launch, and no network
listener in the app itself.
